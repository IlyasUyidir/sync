-- migrate:up

-- R.29 after the replaced home.board() of home_board_reminders. Rules: docs/build/features/home.md.

SET LOCAL ROLE sync_home;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA home FROM PUBLIC;

RESET ROLE;

-- migrate:down
