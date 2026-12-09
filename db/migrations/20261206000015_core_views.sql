-- migrate:up

-- Read models for the screens: one row per thing a screen lists, names joined in. Rules: docs/build/core/read-models.md.
-- Each view runs with the rights of its reader (R.43), so row security still decides what a role sees,
-- except core.user_directory, which shows four columns of core.app_user to every user role (R.38).

SET LOCAL ROLE sync_owner;

-- R.38
CREATE VIEW core.user_directory AS
  SELECT u.id, u.full_name, u.role, u.active FROM core.app_user u;

-- C13.1
CREATE VIEW core.v_ledger_line WITH (security_invoker = true) AS
  SELECT l.entry_id, l.line_no, s.id AS seal_id, e.ref, e.entry_date, e.fiscal_year_id, e.journal_code,
         e.label AS entry_label, e.piece_ref, l.label, l.account_no, l.party_id, p.name AS party_name, l.tax_code,
         l.debit, l.credit, mk.full_name AS maker, ck.full_name AS checker,
         EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id) AS is_reversed,
         e.reverses_entry_id IS NOT NULL AS is_reversal
    FROM core.entry_line l
    JOIN core.entry e ON e.id = l.entry_id
    LEFT JOIN core.entry_seal s ON s.entry_id = e.id
    LEFT JOIN core.party p ON p.id = l.party_id
    LEFT JOIN core.user_directory mk ON mk.id = e.created_by
    LEFT JOIN core.user_directory ck ON ck.id = e.validated_by;

-- C13.2
CREATE VIEW core.v_entry WITH (security_invoker = true) AS
  SELECT e.id, e.ref, e.fiscal_year_id, e.journal_code, e.number, e.entry_date, e.label, e.piece_ref, e.document_id,
         t.debit AS total_debit, t.credit AS total_credit,
         CASE WHEN r.id IS NULL THEN 'validated' ELSE 'reversed' END AS status,
         r.ref AS reversed_by_ref, o.ref AS reverses_ref,
         s.id IS NOT NULL AS sealed, s.id AS seal_id,
         mk.full_name AS maker, ck.full_name AS checker, e.validated_at
    FROM core.entry e
    CROSS JOIN LATERAL (SELECT sum(l.debit) AS debit, sum(l.credit) AS credit
                          FROM core.entry_line l WHERE l.entry_id = e.id) t
    LEFT JOIN core.entry r ON r.reverses_entry_id = e.id
    LEFT JOIN core.entry o ON o.id = e.reverses_entry_id
    LEFT JOIN core.entry_seal s ON s.entry_id = e.id
    LEFT JOIN core.user_directory mk ON mk.id = e.created_by
    LEFT JOIN core.user_directory ck ON ck.id = e.validated_by;

-- C13.3
-- Problems: core checks only; plugin checks run at submit.
CREATE VIEW core.v_draft WITH (security_invoker = true) AS
  SELECT d.id, d.journal_code, d.entry_date, d.label, d.piece_ref, d.document_id, d.status, d.version,
         d.reverses_entry_id, d.template_code, d.template_version,
         coalesce(t.debit, 0) AS total_debit, coalesce(t.credit, 0) AS total_credit,
         coalesce(t.debit, 0) - coalesce(t.credit, 0) AS difference, coalesce(t.n, 0) AS line_count,
         d.created_by, mk.full_name AS maker, d.created_at, d.updated_at, d.submitted_at, d.reject_reason,
         CASE WHEN d.status IN ('draft', 'submitted', 'rejected') THEN core.draft_core_messages(d.id) ELSE '{}' END AS problems
    FROM core.draft_entry d
    LEFT JOIN LATERAL (SELECT sum(l.debit) AS debit, sum(l.credit) AS credit, count(*) AS n
                         FROM core.draft_line l WHERE l.draft_id = d.id) t ON true
    LEFT JOIN core.user_directory mk ON mk.id = d.created_by;

-- C13.4, C3.8
CREATE VIEW core.v_account_tree WITH (security_invoker = true) AS
  SELECT a.number, a.label, a.parent, a.needs_party, a.active,
         a.active AND NOT EXISTS (SELECT 1 FROM core.account c WHERE c.parent = a.number) AS is_postable,
         EXISTS (SELECT 1 FROM core.entry_line l WHERE l.account_no = a.number) AS has_lines
    FROM core.account a;

-- C13.5, C10.3
-- Blockers are asked only of open periods.
CREATE VIEW core.v_period_status WITH (security_invoker = true) AS
  SELECT p.id, p.fiscal_year_id, p.starts_on, p.ends_on, p.status, p.closed_at, cl.full_name AS closed_by,
         (SELECT count(*) FROM core.draft_entry d
           WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN p.starts_on AND p.ends_on) AS live_drafts,
         CASE WHEN p.status = 'open' THEN core.period_blockers(p.id) ELSE '{}' END AS blockers
    FROM core.period p
    LEFT JOIN core.user_directory cl ON cl.id = p.closed_by;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

-- R.38
-- Runs as sync_engine, the one role that reads core.app_user.
ALTER VIEW core.user_directory OWNER TO sync_engine;

GRANT SELECT ON core.user_directory TO accountant, finance_manager, auditor, sysadmin, sync_engine,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;
GRANT SELECT ON core.v_ledger_line, core.v_entry, core.v_draft, core.v_account_tree, core.v_period_status
  TO accountant, finance_manager, auditor;

-- migrate:down
