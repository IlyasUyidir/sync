-- migrate:up

-- The command bar's role holds no write of core and no proof whether or not its plugin is installed: core_plugin_grants
-- left it to cmd_fixes, which a core-only database does not run. Rules: docs/build/PLUGINS.md.

-- C16.14, C16.16, C16.18 (cmd makes no draft and sets no meta, F10.2; in a full build cmd_fixes already did this)
REVOKE EXECUTE ON FUNCTION
  core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb),
  core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea),
  core.draft_set_meta(uuid, jsonb),
  core.draft_meta_put(uuid, jsonb, name, bytea)
  FROM sync_cmd;
REVOKE SELECT ON core.plugin_secret FROM sync_cmd;
DROP POLICY IF EXISTS sync_cmd_select ON core.plugin_secret;

-- migrate:down
