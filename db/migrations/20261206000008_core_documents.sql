-- migrate:up

-- Files behind entries. Rules: docs/build/core/drafts.md (C17).

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

CREATE TABLE core.document (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  filename    text NOT NULL CHECK (length(filename) BETWEEN 1 AND 200),
  mime        text NOT NULL CHECK (mime IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes  int NOT NULL CHECK (size_bytes BETWEEN 1 AND 5242880),
  sha256      bytea NOT NULL UNIQUE CHECK (length(sha256) = 32),
  content     bytea NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid REFERENCES core.app_user,
  CHECK (octet_length(content) = size_bytes)
);

-- ---------------------------------------------------------------- grants

GRANT SELECT ON core.document TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT ON core.document TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.document        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

CREATE POLICY sync_engine_select     ON core.document FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.document FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.document FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.document FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.document FOR SELECT TO auditor USING (true);

-- ---------------------------------------------------------------- helpers

-- Percent-decoding of a URL-encoded header value; null when it is not valid UTF-8.
CREATE FUNCTION core.url_decode(s text) RETURNS text
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_out bytea := ''::bytea;
  v_m   text[];
BEGIN
  IF s IS NULL THEN
    RETURN NULL;
  END IF;
  FOR v_m IN SELECT regexp_matches(s, '%[0-9A-Fa-f]{2}|[^%]+|%', 'g') LOOP
    v_out := v_out || CASE WHEN v_m[1] ~ '^%[0-9A-Fa-f]{2}$' THEN decode(substr(v_m[1], 2), 'hex')
                           ELSE convert_to(v_m[1], 'UTF8') END;
  END LOOP;
  RETURN convert_from(v_out, 'UTF8');
EXCEPTION WHEN others THEN
  RETURN NULL;
END
$$;

-- Content-Disposition for a stored file name: an ASCII fallback and the UTF-8 name, percent-encoded.
CREATE FUNCTION core.content_disposition(filename text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = core, pg_temp
  RETURN format('attachment; filename="%s"; filename*=UTF-8''''%s',
    regexp_replace(filename, '[^A-Za-z0-9._ -]', '_', 'g'),
    (SELECT string_agg(CASE WHEN c ~ '^[A-Za-z0-9._-]$' THEN c
                            ELSE upper(regexp_replace(encode(convert_to(c, 'UTF8'), 'hex'), '(..)', '%\1', 'g')) END,
                       '' ORDER BY n)
       FROM regexp_split_to_table(filename, '') WITH ORDINALITY AS t(c, n)));

-- ---------------------------------------------------------------- triggers

-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.document FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.document FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.document    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- ---------------------------------------------------------------- documents

-- PostgREST answers with whatever Content-Type the function sets for this media type.
CREATE DOMAIN core."*/*" AS bytea;

-- C17.4
CREATE FUNCTION core.document_upload(bytea) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_body bytea := $1;
  v_mime text;
  v_name text;
  v_hash bytea;
  v_id   uuid;
BEGIN
  PERFORM core.me_as('accountant');
  -- C17.1
  IF length(v_body) > 5242880 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT413', MESSAGE = 'Files up to 5 MB', HINT = 'SYNC-DOC-02';
  END IF;
  -- C17.2
  v_mime := CASE WHEN substr(v_body, 1, 5) = '\x255044462d'::bytea THEN 'application/pdf'
                 WHEN substr(v_body, 1, 3) = '\xffd8ff'::bytea THEN 'image/jpeg'
                 WHEN substr(v_body, 1, 8) = '\x89504e470d0a1a0a'::bytea THEN 'image/png' END;
  IF v_body IS NULL OR v_mime IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Only PDF, JPEG or PNG files', HINT = 'SYNC-DOC-01';
  END IF;
  -- Base name only, no control characters, at most 200 characters; 'document' when absent.
  v_name := core.url_decode(core.request_header('sync-filename'));
  v_name := btrim(regexp_replace(regexp_replace(coalesce(v_name, ''), '^.*[/\\]', ''), '[[:cntrl:]]', '', 'g'));
  v_name := left(coalesce(nullif(v_name, ''), 'document'), 200);
  v_hash := sha256(v_body);
  -- C17.3
  INSERT INTO core.document (filename, mime, size_bytes, sha256, content)
  VALUES (v_name, v_mime, length(v_body), v_hash, v_body)
  ON CONFLICT (sha256) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN
    SELECT d.id INTO v_id FROM core.document d WHERE d.sha256 = v_hash;
  END IF;
  RETURN v_id;
END
$$;

-- C17.5
CREATE FUNCTION core.document_file(id uuid) RETURNS core."*/*"
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d core.document;
BEGIN
  SELECT d.* INTO v_d FROM core.document d WHERE d.id = document_file.id;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
  END IF;
  PERFORM set_config('response.headers', json_build_array(
    json_build_object('Content-Type', v_d.mime),
    json_build_object('Content-Disposition', core.content_disposition(v_d.filename)),
    json_build_object('X-Content-Type-Options', 'nosniff'))::text, true);
  RETURN v_d.content;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.url_decode(text) OWNER TO sync_engine;
ALTER FUNCTION core.content_disposition(text) OWNER TO sync_engine;
ALTER FUNCTION core.document_upload(bytea) OWNER TO sync_engine;
ALTER FUNCTION core.document_file(uuid) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.document_upload(bytea) TO accountant;
GRANT EXECUTE ON FUNCTION core.document_file(uuid) TO accountant, finance_manager, auditor;

-- Run inside document_file with the caller's privileges.
GRANT EXECUTE ON FUNCTION core.content_disposition(text) TO accountant, finance_manager, auditor;

-- migrate:down
