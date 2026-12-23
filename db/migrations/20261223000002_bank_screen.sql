-- migrate:up

-- The Bank screen: the statement against the books, line by line, with what each line without its match could be; a draft
-- tied to the line it books, so that its validation matches both; an entry for a line nothing explains; a match by hand,
-- told before it is made. Rules: docs/build/features/bank.md (F5.41 to F5.48).

-- C16.2, C16.12 (bank reads the open invoices for its suggestions, and what an entry's lines need)
GRANT EXECUTE ON FUNCTION core.today() TO sync_bank;
GRANT USAGE ON SCHEMA inv TO sync_bank;
GRANT SELECT ON inv.v_invoice TO sync_bank;
GRANT SELECT ON core.party, core.draft_line, core.tva_rate, core.tva_code TO sync_bank;
CREATE POLICY sync_bank_select ON core.party FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.draft_line FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.tva_rate FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.tva_code FOR SELECT TO sync_bank USING (true);

SET LOCAL ROLE sync_bank;

-- F5.44 (the letters of a label, without its digits: two debits of the same subscription read alike)
CREATE FUNCTION bank.label_key(label text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = bank, pg_temp
  RETURN btrim(regexp_replace(lower(label_key.label), '[^[:alpha:]]+', ' ', 'g'));

CREATE INDEX statement_line_label_key ON bank.statement_line (bank.label_key(label));

-- F5.23 (the live draft tied to a statement line)
CREATE FUNCTION bank.draft_of_line(statement_line_id bigint) RETURNS uuid
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT d.id FROM core.draft_entry d
           WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.meta #>> '{bank,statement_line_id}' = draft_of_line.statement_line_id::text LIMIT 1);

-- What a draft moves on a bank account.
CREATE FUNCTION bank.draft_on(draft_id uuid, account_no text) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT sum(l.debit - l.credit) FROM core.draft_line l
           WHERE l.draft_id = draft_on.draft_id AND l.account_no LIKE draft_on.account_no || '%' AND bank.account_of(l.account_no) = draft_on.account_no);

-- F5.41 to F5.44
CREATE FUNCTION bank.screen(account_no text DEFAULT NULL) RETURNS json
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
    -- F5.43 (an open invoice of the same amount: the party the label names, else the only one there is)
    IF v_steps IS NULL THEN
      SELECT jsonb_build_object('kind', 'invoice', 'invoice_id', y.id, 'ref', y.number, 'party_id', y.party_id, 'party', y.name, 'date', y.due_date) INTO v_steps
        FROM (SELECT v.id, coalesce(v.number, v.supplier_number) AS number, v.party_id, p.name, v.due_date, count(*) OVER () AS many,
                     strpos(' ' || bank.label_key(v_x.label) || ' ', ' ' || split_part(bank.label_key(p.name), ' ', 1) || ' ') > 0 AS named
                FROM inv.v_invoice v JOIN core.party p ON p.id = v.party_id
               WHERE v.kind = CASE WHEN v_x.amount > 0 THEN 'sale' ELSE 'purchase' END AND v.entry_id IS NOT NULL AND v.open_amount = abs(v_x.amount)
                 -- F4.86 (nothing on its way to it already)
                 AND NOT EXISTS (SELECT 1 FROM core.draft_entry d CROSS JOIN LATERAL jsonb_array_elements(d.meta #> '{inv,allocate}') a(e)
                                  WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.meta #> '{inv,payment}' IS NOT NULL AND (a.e ->> 'line_id')::bigint = v.party_line_id)) y
       WHERE (y.named OR y.many = 1) AND y.id <> ALL (v_taken) ORDER BY y.named DESC, y.due_date, y.number LIMIT 1;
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

-- F5.44
CREATE FUNCTION bank.guess(account_no text, label text) RETURNS jsonb
  LANGUAGE plpgsql STABLE
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_r   bank.rule := bank.rule_for(guess.label);
  v_out jsonb;
BEGIN
  IF v_r.account_no IS NOT NULL THEN
    RETURN jsonb_build_object('kind', 'like', 'account_no', v_r.account_no, 'tax_code', NULL, 'party_id', NULL);
  END IF;
  IF bank.label_key(guess.label) = '' THEN
    RETURN NULL;
  END IF;
  -- the other side of the entry of the last line that reads alike, one whose entry has one line beside the bank's and its tax
  SELECT jsonb_build_object('kind', 'like', 'account_no', k.account_no, 'tax_code', k.tax_code, 'party_id', k.party_id) INTO v_out
    FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id AND s.account_no = guess.account_no AND s.voided_at IS NULL
    JOIN bank.match_member m ON m.statement_line_id = l.id
    JOIN bank.match_member b ON b.group_id = m.group_id AND b.entry_line_id IS NOT NULL
    JOIN core.entry_line x ON x.id = b.entry_line_id
    JOIN core.entry_line k ON k.entry_id = x.entry_id AND k.id <> x.id AND left(k.account_no, 4) NOT IN ('3455', '4455')
    JOIN core.account a ON a.number = k.account_no AND a.active
   WHERE bank.label_key(l.label) = bank.label_key(guess.label) AND bank.is_active(m.group_id)
     AND (SELECT count(*) FROM core.entry_line o WHERE o.entry_id = x.entry_id AND o.id <> x.id AND left(o.account_no, 4) NOT IN ('3455', '4455')) = 1
   ORDER BY l.op_date DESC, l.id DESC LIMIT 1;
  RETURN v_out;
END
$$;

-- F5.45 (the draft that books a statement line on an account: the bank's side, the other, and its TVA taken out of it)
CREATE FUNCTION bank.line_entry(statement_line_id bigint, account_no text, party_id uuid DEFAULT NULL, tax_code text DEFAULT NULL, label text DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_l    bank.statement_line;
  v_a    bank.account;
  v_acc  core.account;
  v_rate numeric;
  v_ttc  numeric;
  v_ht   numeric;
  v_tax  text;
  v_out  boolean;
  v_say  text;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = line_entry.statement_line_id;
  SELECT a.* INTO v_a FROM bank.account a JOIN bank.statement s ON s.account_no = a.account_no WHERE s.id = v_l.statement_id;
  SELECT x.* INTO v_acc FROM core.account x WHERE x.number = line_entry.account_no AND x.active;
  IF v_l.id IS NULL OR v_acc.number IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = CASE WHEN v_l.id IS NULL THEN 'No such statement line' ELSE 'No such account' END;
  END IF;
  v_ttc := abs(v_l.amount);
  v_ht := v_ttc;
  v_out := v_l.amount < 0;
  v_say := coalesce(nullif(btrim(line_entry.label), ''), v_l.label);
  IF line_entry.tax_code IS NOT NULL THEN
    v_tax := CASE left(v_acc.number, 1) WHEN '6' THEN '34552' WHEN '7' THEN '4455' END;
    IF v_tax IS NULL THEN
      PERFORM bank.bad_input('TVA goes with an expense or an income account');
    END IF;
    -- C6.7
    SELECT r.rate INTO v_rate FROM core.tva_rate r JOIN core.tva_code c ON c.code = r.code AND c.active
     WHERE r.code = line_entry.tax_code AND r.valid_from <= v_l.op_date ORDER BY r.valid_from DESC, r.id DESC LIMIT 1;
    IF v_rate IS NULL THEN
      PERFORM bank.bad_input('This TVA code has no rate on that day');
    END IF;
    v_ht := round(v_ttc / (1 + v_rate), 2);
  END IF;
  RETURN (
    WITH l AS (
      SELECT 1 AS o, v_a.account_no AS account_no, NULL::uuid AS party_id, NULL::text AS tax_code, NOT v_out AS debit, v_ttc AS amount
      UNION ALL SELECT 2, v_acc.number, line_entry.party_id, line_entry.tax_code, v_out, v_ht
      UNION ALL SELECT 3, v_tax, NULL, line_entry.tax_code, v_out, v_ttc - v_ht WHERE v_ttc > v_ht)
    SELECT json_build_object('needs_party', v_acc.needs_party AND line_entry.party_id IS NULL,
      -- as core.draft_save takes it (C7.26)
      'draft', json_build_object('journal', v_a.journal_code, 'date', v_l.op_date, 'label', v_say, 'piece_ref', coalesce(nullif(btrim(v_l.ref), ''), 'REL-' || to_char(v_l.op_date, 'YYYYMMDD') || '-' || v_l.line_no),
        'document_id', NULL, 'lines', (SELECT json_agg(json_build_object('account_no', l.account_no, 'party_id', l.party_id, 'label', NULL, 'tax_code', l.tax_code,
          'debit', CASE WHEN l.debit THEN round(l.amount, 2)::text END, 'credit', CASE WHEN NOT l.debit THEN round(l.amount, 2)::text END) ORDER BY l.debit DESC, l.o) FROM l)),
      'lines', (SELECT json_agg(json_build_object('account_no', l.account_no, 'account', a.label, 'tax_code', l.tax_code, 'debit', round(CASE WHEN l.debit THEN l.amount ELSE 0 END, 2)::text,
          'credit', round(CASE WHEN l.debit THEN 0 ELSE l.amount END, 2)::text) ORDER BY l.debit DESC, l.o) FROM l JOIN core.account a ON a.number = l.account_no)));
END
$$;

-- F5.46
CREATE FUNCTION bank.draft_link(draft_id uuid, statement_line_id bigint) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_l   bank.statement_line;
  v_s   bank.statement;
  v_d   core.draft_entry;
  v_sum numeric;
  v_g   bigint;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = draft_link.statement_line_id;
  IF v_l.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement line';
  END IF;
  -- F5.17
  PERFORM bank.lock((SELECT s.account_no FROM bank.statement s WHERE s.id = v_l.statement_id));
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_l.id));
  END IF;
  v_g := bank.group_of_statement_line(v_l.id);
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-06', format('Line already matched in group %s', v_g));
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_link.draft_id;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  -- F5.23 (one live draft a line, one line a draft; C9.2: a reversal draft gets no meta)
  IF coalesce(bank.draft_of_line(v_l.id), v_d.id) <> v_d.id OR v_d.reverses_entry_id IS NOT NULL
     OR coalesce(v_d.meta #>> '{bank,statement_line_id}', v_l.id::text) <> v_l.id::text THEN
    PERFORM bank.raise('SYNC-BNK-06', 'Line already matched by an open draft; finish or discard it first');
  END IF;
  v_sum := coalesce(bank.draft_on(v_d.id, v_s.account_no), 0);
  IF v_sum <> v_l.amount THEN
    PERFORM bank.raise('SYNC-BNK-05', format('Group doesn''t balance (difference %s)', core.fmt_amount(v_l.amount - v_sum)));
  END IF;
  -- C16.4 (its maker, while it can be edited)
  PERFORM core.draft_set_meta(v_d.id, jsonb_build_object('statement_line_id', v_l.id));
  PERFORM core.audit('plugin', 'bank_draft_link', 'draft_entry', v_d.id::text, NULL, jsonb_build_object('statement_line_id', v_l.id), NULL);
END
$$;

-- F5.47 (the two sides of a match by hand, before it is made)
CREATE FUNCTION bank.match_check(statement_line_ids bigint[], entry_line_ids bigint[]) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
DECLARE
  v_s numeric;
  v_b numeric;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT coalesce(sum(l.amount), 0) INTO v_s FROM bank.statement_line l WHERE l.id = ANY (match_check.statement_line_ids);
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_b FROM core.entry_line l
   WHERE l.id = ANY (match_check.entry_line_ids) AND bank.account_of(l.account_no) IS NOT NULL;
  RETURN json_build_object('statement', round(v_s, 2)::text, 'books', round(v_b, 2)::text, 'apart', round(abs(v_s - v_b), 2)::text,
    -- F5.15
    'ready', v_s = v_b AND cardinality(match_check.statement_line_ids) >= 1 AND cardinality(match_check.entry_line_ids) >= 1
             AND 1 IN (cardinality(match_check.statement_line_ids), cardinality(match_check.entry_line_ids)));
END
$$;

-- F5.48 (what an import needs before its file is read)
CREATE FUNCTION bank.import_form(account_no text) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s bank.statement;
BEGIN
  PERFORM core.me_as('accountant');
  IF NOT EXISTS (SELECT 1 FROM bank.account a WHERE a.account_no = import_form.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such bank account';
  END IF;
  v_s := bank.latest_statement(import_form.account_no);
  RETURN json_build_object(
    'profiles', (SELECT coalesce(json_agg(to_jsonb(p) ORDER BY p.name, p.id), '[]') FROM bank.import_profile p WHERE p.account_no = import_form.account_no),
    -- F5.9, F5.10 (the next statement starts the day after, at the closing balance)
    'last', CASE WHEN v_s.id IS NOT NULL THEN json_build_object('id', v_s.id, 'filename', v_s.filename, 'date_from', v_s.date_from, 'date_to', v_s.date_to, 'closing', round(v_s.closing_balance, 2)::text,
      'next', v_s.date_to + 1, 'matched', EXISTS (SELECT 1 FROM bank.statement_line l WHERE l.statement_id = v_s.id AND bank.group_of_statement_line(l.id) IS NOT NULL)) END);
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION bank.label_key(text), bank.draft_of_line(bigint), bank.draft_on(uuid, text), bank.screen(text), bank.guess(text, text),
  bank.line_entry(bigint, text, uuid, text, text), bank.draft_link(uuid, bigint), bank.match_check(bigint[], bigint[]), bank.import_form(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bank.screen(text) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION bank.line_entry(bigint, text, uuid, text, text), bank.draft_link(uuid, bigint), bank.match_check(bigint[], bigint[]), bank.import_form(text) TO accountant;

-- migrate:down
