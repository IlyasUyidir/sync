-- migrate:up

-- What Settings draws beside each setting: the months of the years, what each journal holds, what a party owes. It reads only.

SET LOCAL ROLE sync_owner;

-- F1.30 (as the caller, a books reader)
CREATE FUNCTION core.settings_use() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT json_build_object(
    'months', (SELECT coalesce(json_agg(json_build_object('year_id', p.fiscal_year_id, 'starts_on', p.starts_on, 'status', p.status) ORDER BY p.starts_on), '[]') FROM core.period p),
    'journals', (SELECT coalesce(json_agg(json_build_object('code', x.journal_code, 'entries', x.entries, 'last_ref', e.ref, 'last_on', e.entry_date) ORDER BY x.journal_code), '[]')
                   FROM (SELECT g.journal_code, count(*) AS entries, max(g.id) AS last_id FROM core.entry g GROUP BY g.journal_code) x JOIN core.entry e ON e.id = x.last_id))
$$;

-- What they owe, and what is owed to them, today; as text, as every amount is.
CREATE FUNCTION core.party_sides(party_id uuid) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT json_build_object('they_owe', round(coalesce(sum(b.balance) FILTER (WHERE b.balance > 0), 0), 2)::text, 'you_owe', round(coalesce(-sum(b.balance) FILTER (WHERE b.balance < 0), 0), 2)::text)
    FROM core.party_balance(party_sides.party_id, core.today()) b
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.settings_use(), core.party_sides(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.settings_use() TO finance_manager;
GRANT EXECUTE ON FUNCTION core.party_sides(uuid) TO accountant, finance_manager;

-- migrate:down
