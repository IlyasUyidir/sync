-- migrate:up

-- What adding a statement shows: the ones before it, and whether its file goes from its opening to its closing balance. It reads only.

SET LOCAL ROLE sync_bank;

-- F5.55 (as the caller): the last statements of an account, the oldest first; `whole`: it covers its month, up to its last day.
CREATE FUNCTION bank.statements(account_no text) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
AS $$
  SELECT coalesce(json_agg(json_build_object('id', x.id, 'date_from', x.date_from, 'date_to', x.date_to, 'closing', round(x.closing_balance, 2)::text, 'whole', x.whole) ORDER BY x.date_from), '[]')
    FROM (SELECT s.id, s.date_from, s.date_to, s.closing_balance,
                 date_trunc('month', s.date_from) = date_trunc('month', s.date_to) AND s.date_to = (date_trunc('month', s.date_to) + interval '1 month - 1 day')::date
                 AND coalesce(lag(s.date_to) OVER (ORDER BY s.date_from) < date_trunc('month', s.date_from), true) AS whole
            FROM bank.statement s WHERE s.account_no = statements.account_no AND s.voided_at IS NULL
           ORDER BY s.date_from DESC LIMIT 7) x
$$;

-- F5.56: what F5.8 will ask of a statement, before it is sent: its lines added up, and how far they end from its closing balance.
CREATE FUNCTION bank.statement_check(opening numeric, closing numeric, amounts numeric[]) RETURNS json
  LANGUAGE sql IMMUTABLE
  SET search_path = bank, pg_temp
AS $$
  SELECT json_build_object('total', round(x.total, 2)::text, 'apart', round(abs(statement_check.opening + x.total - statement_check.closing), 2)::text,
                           'even', statement_check.opening + x.total = statement_check.closing)
    FROM (SELECT coalesce(sum(a), 0) AS total FROM unnest(statement_check.amounts) a) x
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION bank.statements(text), bank.statement_check(numeric, numeric, numeric[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bank.statements(text), bank.statement_check(numeric, numeric, numeric[]) TO accountant;

-- migrate:down
