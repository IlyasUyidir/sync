-- migrate:up

-- Each plugin role keeps only the writes of core that its own functions call, and its proof only when it makes drafts
-- or sets meta. Rules: docs/build/PLUGINS.md.

-- C16.16, C16.18 (tva makes drafts from lines; inv, bank and tva set meta; cmd gave up all four in cmd_fixes)
REVOKE EXECUTE ON FUNCTION
  core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb),
  core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea)
  FROM sync_inbox, sync_inv, sync_bank, sync_rep, sync_close, sync_home;
REVOKE EXECUTE ON FUNCTION
  core.draft_set_meta(uuid, jsonb),
  core.draft_meta_put(uuid, jsonb, name, bytea)
  FROM sync_inbox, sync_rep, sync_close, sync_home;
REVOKE SELECT ON core.plugin_secret FROM sync_inbox, sync_rep, sync_close, sync_home;
DROP POLICY sync_inbox_select ON core.plugin_secret;
DROP POLICY sync_rep_select ON core.plugin_secret;
DROP POLICY sync_close_select ON core.plugin_secret;
DROP POLICY sync_home_select ON core.plugin_secret;

-- C16.16, G5.4 (audit rows from inbox, inv, bank, tva and close; refusal rows from tva and close. The seed rows of the
-- plugin migrations are written after RESET ROLE, as the migration role.)
REVOKE EXECUTE ON FUNCTION
  core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid)
  FROM sync_rep, sync_home, sync_cmd;
REVOKE EXECUTE ON FUNCTION
  core.refusal(text, text, text, text, text, text)
  FROM sync_inbox, sync_inv, sync_bank, sync_rep, sync_home, sync_cmd;

-- migrate:down
