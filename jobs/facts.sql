-- P5.1: what a manifest says of the books, as one line of JSON: the same on the restored copy (P5.6).
-- `books` names the installation (its first audit row), so the backups of one are never pruned for those of another.
SELECT json_build_object(
  'books', (SELECT left(encode(a.hash, 'hex'), 8) FROM core.audit_log a ORDER BY a.id LIMIT 1),
  'heads', json_build_object(
    'ledger', (SELECT json_build_array(s.id, encode(s.hash, 'hex')) FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1),
    'audit', (SELECT json_build_array(a.id, encode(a.hash, 'hex')) FROM core.audit_log a ORDER BY a.id DESC LIMIT 1)),
  'entries', (SELECT count(*) FROM core.entry),
  'trial_balance', (
    SELECT encode(sha256(convert_to(coalesce(string_agg(format('%s|%s|%s|%s', t.year, t.account_no, t.debit, t.credit), E'\n'
                                                        ORDER BY t.year, t.account_no COLLATE "C"), ''), 'UTF8')), 'hex')
      FROM (SELECT e.fiscal_year_id AS year, l.account_no, sum(l.debit) AS debit, sum(l.credit) AS credit
              FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id GROUP BY e.fiscal_year_id, l.account_no) t),
  'closed_years', (SELECT coalesce(json_agg(y.label ORDER BY y.starts_on), '[]') FROM core.fiscal_year y WHERE y.status = 'closed'));
