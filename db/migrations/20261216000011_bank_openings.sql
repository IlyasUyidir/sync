-- migrate:up

-- Bank after the second review: a balance read at an older seal carries every year whose opening entries that seal does
-- not hold yet. Rules: docs/build/features/bank.md.

SET LOCAL ROLE sync_bank;

-- F5.25 (the balance of the account and its sub-accounts at the end of day d, within d's fiscal year; while no opening
-- entry of that year is visible at the seal, plus the balance at the end of the year before, read the same way, so a seal
-- older than two openings still counts each year's movements once; null when no fiscal year holds d)
CREATE OR REPLACE FUNCTION bank.ledger_at(account_no text, d date, upto_seal bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (WITH RECURSIVE y (id, starts_on, upto) AS (
            SELECT x.id, x.starts_on, ledger_at.d FROM core.fiscal_year x WHERE ledger_at.d BETWEEN x.starts_on AND x.ends_on
            UNION ALL
            SELECT p.id, p.starts_on, p.ends_on FROM y JOIN core.fiscal_year p ON p.ends_on = y.starts_on - 1
             WHERE NOT EXISTS (SELECT 1 FROM core.entry e JOIN core.entry_seal z ON z.entry_id = e.id
                                WHERE e.fiscal_year_id = y.id AND e.journal_code = 'AN'
                                  AND (ledger_at.upto_seal IS NULL OR z.id <= ledger_at.upto_seal)))
          SELECT sum(b.closing) FROM y CROSS JOIN LATERAL core.account_balance(ledger_at.account_no, y.starts_on, y.upto,
                                                                               ledger_at.upto_seal) b);

RESET ROLE;

-- migrate:down
