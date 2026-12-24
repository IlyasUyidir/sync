-- P6.3, P6.6: the rows and the cursors, together.
BEGIN;
CREATE TEMP TABLE got (j jsonb) ON COMMIT DROP;
CREATE TEMP TABLE after (line text) ON COMMIT DROP;
\set copy_rows '\\copy got FROM ' :'rows' ' WITH (FORMAT csv, QUOTE E''\\x01'', DELIMITER E''\\x02'')'
:copy_rows
\set copy_after '\\copy after FROM ' :'after' ' WITH (FORMAT csv, QUOTE E''\\x01'', DELIMITER E''\\x02'')'
:copy_after
INSERT INTO ops.tech_log (at, source, level, message, http_method, http_path, http_status, duration_ms, user_id, ip, sqlstate, db_role)
SELECT CASE jsonb_typeof(j -> 'at') WHEN 'number' THEN to_timestamp((j ->> 'at')::float8) ELSE (j ->> 'at')::timestamptz END,
       j ->> 'source', j ->> 'level', j ->> 'message', j ->> 'http_method', j ->> 'http_path', (j ->> 'http_status')::smallint,
       (j ->> 'duration_ms')::int, (j ->> 'user_id')::uuid, (j ->> 'ip')::inet, j ->> 'sqlstate', j ->> 'db_role'
  FROM got;
INSERT INTO ops.log_cursor (file, inode, "offset")
SELECT split_part(line, ' ', 1), split_part(line, ' ', 2)::bigint, split_part(line, ' ', 3)::bigint FROM after
ON CONFLICT (file) DO UPDATE SET inode = excluded.inode, "offset" = excluded."offset";
COMMIT;
