-- migrate:up

-- The invoice the Bank screen offers a line: of the party its label names best, never one a reversal or a credit note
-- waits on. Rules: docs/build/features/bank.md (F5.43).

SET LOCAL ROLE sync_bank;

-- F5.43 (how many words of a party's name a label says, but for its legal form)
CREATE FUNCTION bank.named(label text, name text) RETURNS bigint
  LANGUAGE sql IMMUTABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT count(DISTINCT w) FROM unnest(string_to_array(bank.label_key(named.name), ' ')) w
           WHERE length(w) > 1 AND w NOT IN ('sarl', 'sa', 'sas', 'snc', 'au', 'ste', 'société', 'societe', 'et', 'de', 'du', 'des', 'la', 'le', 'les')
             AND strpos(' ' || bank.label_key(named.label) || ' ', ' ' || w || ' ') > 0);

CREATE OR REPLACE FUNCTION bank.screen(account_no text DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_page   int := 50;
  v_me     uuid;
  v_today  date := core.today();
  v_a      bank.account;
  v_s      bank.statement;
  v_r      record;
  v_rows   jsonb := '[]';
  v_row    jsonb;
  v_n      bigint;
  v_open   int;
  v_waits  int;
  v_x      record;
  v_used   bigint[] := '{}';
  v_taken  uuid[] := '{}';
  v_steps  jsonb;
  v_run    numeric;
BEGIN
  PERFORM bank.check_reader();
  SELECT m.user_id INTO v_me FROM core.me() m;
  SELECT a.* INTO v_a FROM bank.account a
   WHERE CASE WHEN screen.account_no IS NULL THEN a.active ELSE a.account_no = screen.account_no END ORDER BY a.account_no LIMIT 1;
  IF v_a.account_no IS NULL AND screen.account_no IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such bank account';
  END IF;
  v_s := bank.latest_statement(v_a.account_no);
  -- F5.25 (as of today, or of the statement's last day when the books are behind it; no row without a statement)
  SELECT x.* INTO v_r FROM bank.reconciliation(v_a.account_no, greatest(v_today, v_s.date_to)) x;
  v_open := coalesce(jsonb_array_length(v_r.unmatched_statement), 0);
  v_waits := coalesce(jsonb_array_length(v_r.unmatched_ledger), 0);

  -- F5.43 (the statement's lines, the oldest first, each with what it could be)
  FOR v_x IN
    SELECT (s.e ->> 'op_date')::date AS on_date, (s.e ->> 'statement_line_id')::bigint AS id, s.e ->> 'label' AS label, s.e ->> 'ref' AS ref, (s.e ->> 'amount')::numeric AS amount
      FROM jsonb_array_elements(v_r.unmatched_statement) s(e) ORDER BY 1, 2 LIMIT v_page
  LOOP
    v_row := jsonb_build_object('side', 'statement', 'id', v_x.id, 'date', v_x.on_date, 'label', v_x.label, 'ref', v_x.ref, 'amount', round(v_x.amount, 2)::text);
    -- F5.23 (the draft that books it)
    SELECT jsonb_build_object('kind', 'draft', 'draft_id', d.id, 'version', d.version, 'status', d.status, 'ref', d.piece_ref, 'label', d.label, 'date', d.entry_date,
                              'mine', d.created_by = v_me, 'maker', (SELECT u.full_name FROM core.user_directory u WHERE u.id = d.created_by), 'tied', true)
      INTO v_steps FROM core.draft_entry d WHERE d.id = bank.draft_of_line(v_x.id);
    -- F5.20 (an entry of the same amount within 5 days, the nearest)
    IF v_steps IS NULL THEN
      SELECT jsonb_build_object('kind', 'entry', 'entry_line_id', l.id, 'entry_id', e.id, 'ref', e.ref, 'label', coalesce(l.label, e.label), 'date', e.entry_date,
                                'days', abs(e.entry_date - v_x.on_date)), l.id
        INTO v_steps, v_n
        FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
       WHERE e.entry_date BETWEEN v_x.on_date - 5 AND v_x.on_date + 5 AND l.account_no LIKE v_a.account_no || '%' AND l.debit - l.credit = v_x.amount
         AND l.id <> ALL (v_used) AND bank.entry_line_ok(v_a.account_no, l.id) AND bank.group_of_entry_line(l.id) IS NULL AND NOT bank.being_reversed(e.id)
       ORDER BY abs(e.entry_date - v_x.on_date), e.entry_date, l.id LIMIT 1;
      IF v_steps IS NOT NULL THEN
        v_used := v_used || v_n;
      END IF;
    END IF;
    -- F5.43 (a draft of the same amount within 5 days, tied to no line yet)
    IF v_steps IS NULL THEN
      SELECT jsonb_build_object('kind', 'draft', 'draft_id', d.id, 'version', d.version, 'status', d.status, 'ref', d.piece_ref, 'label', d.label, 'date', d.entry_date,
                                'mine', d.created_by = v_me, 'maker', (SELECT u.full_name FROM core.user_directory u WHERE u.id = d.created_by), 'tied', false,
                                'days', abs(d.entry_date - v_x.on_date))
        INTO v_steps
        FROM core.draft_entry d
       WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_x.on_date - 5 AND v_x.on_date + 5 AND d.reverses_entry_id IS NULL
         AND d.meta #> '{bank,statement_line_id}' IS NULL AND d.id <> ALL (v_taken) AND bank.draft_on(d.id, v_a.account_no) = v_x.amount
       ORDER BY abs(d.entry_date - v_x.on_date), d.created_at, d.id LIMIT 1;
      IF v_steps IS NOT NULL THEN
        v_taken := v_taken || (v_steps ->> 'draft_id')::uuid;
      END IF;
    END IF;
    -- F5.43 (an open invoice of the same amount, nothing on its way to it: the party the label names best, else the only one there is)
    IF v_steps IS NULL THEN
      SELECT jsonb_build_object('kind', 'invoice', 'invoice_id', y.id, 'ref', y.number, 'party_id', y.party_id, 'party', y.name, 'date', y.due_date,
                                'named', y.words > 0 AND y.words = bank.named(y.name, y.name)) INTO v_steps
        FROM (SELECT x.*, count(*) OVER () AS many,
                     count(*) FILTER (WHERE x.words > 0) OVER (PARTITION BY x.words) - count(*) FILTER (WHERE x.words > 0) OVER (PARTITION BY x.words, x.party_id) AS others
                FROM (SELECT v.id, coalesce(v.number, v.supplier_number) AS number, v.party_id, p.name, v.due_date, bank.named(v_x.label, p.name) AS words
                        FROM inv.v_invoice v JOIN core.party p ON p.id = v.party_id
                       WHERE v.kind = CASE WHEN v_x.amount > 0 THEN 'sale' ELSE 'purchase' END AND v.entry_id IS NOT NULL AND v.open_amount = abs(v_x.amount)
                         -- F4.35, F4.86 (a payment, a credit note or a reversal waits)
                         AND NOT bank.being_reversed(v.entry_id)
                         AND NOT EXISTS (SELECT 1 FROM inv.v_invoice c JOIN core.draft_entry d ON d.id = c.draft_id
                                          WHERE c.credits_invoice_id = v.id AND d.status IN ('draft', 'submitted', 'rejected'))
                         AND NOT EXISTS (SELECT 1 FROM core.draft_entry d CROSS JOIN LATERAL jsonb_array_elements(d.meta #> '{inv,allocate}') a(e)
                                          WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.meta #> '{inv,payment}' IS NOT NULL AND (a.e ->> 'line_id')::bigint = v.party_line_id)) x) y
       WHERE y.id <> ALL (v_taken)
         AND CASE WHEN y.words = 0 THEN y.many = 1
                  -- two parties named as well, or another party named better: a guess would pay the wrong one
                  ELSE y.others = 0 AND NOT EXISTS (SELECT 1 FROM core.party p WHERE p.active AND p.id <> y.party_id AND bank.named(v_x.label, p.name) > y.words) END
       ORDER BY y.due_date, y.number LIMIT 1;
      IF v_steps IS NOT NULL THEN
        v_taken := v_taken || (v_steps ->> 'invoice_id')::uuid;
      END IF;
    END IF;
    -- F5.44 (what it is booked on: its bank rule's account, else the account the last line like it went to)
    IF v_steps IS NULL THEN
      v_steps := bank.guess(v_a.account_no, v_x.label);
    END IF;
    v_rows := v_rows || (v_row || jsonb_build_object('match', v_steps));
    v_steps := NULL;
  END LOOP;
  -- the entries no line takes as its likely match, then both sides by date
  SELECT coalesce(jsonb_agg(z.x ORDER BY z.d, z.side, z.i), '[]') INTO v_rows FROM (
    SELECT y.* FROM (
      SELECT s.x, (s.x ->> 'date')::date AS d, 0 AS side, (s.x ->> 'id')::bigint AS i FROM jsonb_array_elements(v_rows) s(x)
      UNION ALL
      SELECT jsonb_build_object('side', 'books', 'id', (b.e ->> 'entry_line_id')::bigint, 'date', b.e ->> 'entry_date', 'label', b.e ->> 'label', 'ref', b.e ->> 'ref',
               'amount', round((b.e ->> 'amount')::numeric, 2)::text, 'entry_id', (b.e ->> 'entry_id')::bigint, 'days', v_today - (b.e ->> 'entry_date')::date),
             (b.e ->> 'entry_date')::date, 1, (b.e ->> 'entry_line_id')::bigint
        FROM jsonb_array_elements(v_r.unmatched_ledger) b(e) WHERE (b.e ->> 'entry_line_id')::bigint <> ALL (v_used)) y
     ORDER BY y.d, y.side, y.i LIMIT v_page) z;

  -- F5.42 (from the books to the statement: each difference a step, or one step a side when there are many)
  v_steps := '[]';
  IF v_r.ledger_balance IS NOT NULL THEN
    v_run := v_r.ledger_balance;
    v_steps := v_steps || jsonb_build_object('kind', 'books', 'label', NULL, 'amount', round(v_run, 2)::text, 'from', '0.00', 'to', round(v_run, 2)::text);
    FOR v_x IN
      SELECT z.kind, z.label, z.n, z.amount, nullif(z.i, 0) AS id FROM (
        SELECT 0 AS o, 'start' AS kind, NULL::text AS label, 1 AS n, -v_r.start_difference AS amount, NULL::date AS d, 0::bigint AS i WHERE v_r.start_difference <> 0
        UNION ALL
        SELECT 1, 'statement', s.e ->> 'label', 1, (s.e ->> 'amount')::numeric, (s.e ->> 'op_date')::date, (s.e ->> 'statement_line_id')::bigint
          FROM jsonb_array_elements(v_r.unmatched_statement) s(e) WHERE v_open <= 4
        UNION ALL
        SELECT 1, 'statement', NULL, v_open, v_r.unmatched_statement_total, NULL, 0 WHERE v_open > 4
        UNION ALL
        SELECT 2, 'books', b.e ->> 'label', 1, -(b.e ->> 'amount')::numeric, (b.e ->> 'entry_date')::date, (b.e ->> 'entry_line_id')::bigint
          FROM jsonb_array_elements(v_r.unmatched_ledger) b(e) WHERE v_waits <= 3
        UNION ALL
        SELECT 2, 'books', NULL, v_waits, -v_r.unmatched_ledger_total, NULL, 0 WHERE v_waits > 3) z ORDER BY z.o, z.d, z.i
    LOOP
      v_steps := v_steps || jsonb_build_object('kind', CASE v_x.kind WHEN 'books' THEN 'waits' ELSE v_x.kind END, 'id', v_x.id, 'label', v_x.label, 'count', v_x.n,
        'amount', round(v_x.amount, 2)::text, 'from', round(v_run, 2)::text, 'to', round(v_run + v_x.amount, 2)::text);
      v_run := v_run + v_x.amount;
    END LOOP;
    v_steps := v_steps || jsonb_build_object('kind', 'bank', 'label', NULL, 'amount', round(v_r.statement_balance, 2)::text, 'from', '0.00', 'to', round(v_r.statement_balance, 2)::text);
  END IF;

  RETURN json_build_object(
    'as_of', v_today,
    'accounts', (SELECT coalesce(json_agg(json_build_object('account_no', a.account_no, 'bank', a.bank_name) ORDER BY a.account_no), '[]') FROM bank.account a WHERE a.active OR a.account_no = v_a.account_no),
    'account_no', v_a.account_no, 'bank', v_a.bank_name, 'journal', v_a.journal_code,
    -- the last digits of its RIB
    'ending', right(v_a.rib, 4),
    'statement', CASE WHEN v_s.id IS NOT NULL THEN json_build_object('id', v_s.id, 'date_from', v_s.date_from, 'date_to', v_s.date_to, 'filename', v_s.filename) END,
    -- the last day up to which no statement line waits
    'reconciled', (SELECT max(s.date_to) FROM bank.statement s WHERE s.account_no = v_a.account_no AND s.voided_at IS NULL
                     AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_r.unmatched_statement) u(e) WHERE (u.e ->> 'op_date')::date <= s.date_to)),
    'statement_balance', round(v_r.statement_balance, 2)::text, 'ledger_balance', round(v_r.ledger_balance, 2)::text,
    'apart', round(abs(v_r.statement_balance - v_r.ledger_balance), 2)::text,
    'even', v_open = 0 AND coalesce(v_r.start_difference, 0) = 0, 'open', v_open, 'waits', v_waits,
    'rows', v_rows, 'more', v_open + v_waits - cardinality(v_used) - jsonb_array_length(v_rows), 'steps', v_steps,
    -- F5.42 (the groups of the latest statement)
    'matched', (
      WITH g AS (
        SELECT m.group_id, min(l.op_date) AS on_date, sum(l.amount) AS amount, count(*) AS n, min(l.id) AS first
          FROM bank.statement_line l JOIN bank.match_member m ON m.statement_line_id = l.id
         WHERE l.statement_id = v_s.id AND bank.is_active(m.group_id) GROUP BY m.group_id)
      SELECT json_build_object('lines', coalesce(sum(g.n), 0), 'entries', (SELECT count(*) FROM bank.match_member b JOIN g x ON x.group_id = b.group_id WHERE b.entry_line_id IS NOT NULL),
               'amount', round(coalesce(sum(g.amount), 0), 2)::text,
               'groups', coalesce(json_agg(json_build_object('group_id', g.group_id, 'date', g.on_date, 'amount', round(g.amount, 2)::text, 'lines', g.n,
                 'label', (SELECT l.label FROM bank.statement_line l WHERE l.id = g.first),
                 'entries', (SELECT json_agg(json_build_object('entry_id', e.id, 'ref', e.ref, 'date', e.entry_date, 'piece_ref', e.piece_ref) ORDER BY e.entry_date, e.id)
                               FROM bank.match_member b JOIN core.entry_line k ON k.id = b.entry_line_id JOIN core.entry e ON e.id = k.entry_id WHERE b.group_id = g.group_id))
                 ORDER BY g.on_date, g.first), '[]'))
        FROM g));
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON FUNCTION bank.named(text, text) FROM PUBLIC;

-- migrate:down
