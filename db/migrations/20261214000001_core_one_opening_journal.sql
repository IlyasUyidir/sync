-- migrate:up

-- AN is the only opening journal. Rules: docs/build/core/referentials.md.

-- C5.8 (backstop of core.journal_create)
CREATE UNIQUE INDEX journal_one_opening ON core.journal (kind) WHERE kind = 'opening';

-- C5.22, C5.8
CREATE OR REPLACE FUNCTION core.journal_create(code text, label text, kind text, account_no text DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  -- C5.8, N.10
  IF journal_create.kind = 'opening' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'AN is the only opening journal';
  END IF;
  -- C5.9
  INSERT INTO core.journal (code, label, kind, account_no)
  VALUES (journal_create.code, btrim(journal_create.label), journal_create.kind, journal_create.account_no)
  ON CONFLICT (code) DO NOTHING;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
END
$$;

-- migrate:down
