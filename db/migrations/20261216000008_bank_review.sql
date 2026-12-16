-- migrate:up

-- Bank after the final review: while a year's opening entries wait, the reconciliation counts the balance they will
-- carry. Rules: docs/build/features/bank.md.

SET LOCAL ROLE sync_bank;

-- F5.25 (the balance of the account and its sub-accounts at the end of day d, within d's fiscal year, its opening entries
-- included; while none is visible at the seal, the closing of the year before, which they will carry; null when no fiscal
-- year holds d)
CREATE OR REPLACE FUNCTION bank.ledger_at(account_no text, d date, upto_seal bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT b.closing
                 + CASE WHEN p.id IS NULL OR EXISTS (SELECT 1 FROM core.entry e JOIN core.entry_seal z ON z.entry_id = e.id
                                                      WHERE e.fiscal_year_id = y.id AND e.journal_code = 'AN'
                                                        AND (ledger_at.upto_seal IS NULL OR z.id <= ledger_at.upto_seal))
                        THEN 0
                        ELSE coalesce((SELECT c.closing FROM core.account_balance(ledger_at.account_no, p.starts_on, p.ends_on,
                                                                                  ledger_at.upto_seal) c), 0) END
            FROM core.fiscal_year y
            CROSS JOIN LATERAL core.account_balance(ledger_at.account_no, y.starts_on, ledger_at.d, ledger_at.upto_seal) b
            LEFT JOIN core.fiscal_year p ON p.ends_on = y.starts_on - 1
           WHERE ledger_at.d BETWEEN y.starts_on AND y.ends_on);

RESET ROLE;

-- migrate:down
