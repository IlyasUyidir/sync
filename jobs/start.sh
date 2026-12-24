#!/bin/sh
# The jobs service (P6.1). No run can be under way as it starts: one still open was cut short (P6.13).
. "$(dirname "$0")/lib.sh"
rm -rf "${work:?}"/*
as_ops sql -c "UPDATE ops.job_run SET status = 'failed', finished_at = clock_timestamp(), detail = '{\"error\": \"Cut short\"}' WHERE status = 'running'"
touch "$work/alive"
sh "$here/overdue.sh" &
exec supercronic -quiet -passthrough-logs "$here/crontab"
