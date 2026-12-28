# One line of a log as the fields of ops.tech_log, or nothing. P6.4: a path without its query string, no header.
# P6.5: of the database, never a statement, its parameters or a detail. The words of a refusal (PT…) or of a value refused (22…)
# may name a customer or an amount, which the sysadmin never reads (D2): its code stands for them.
def said: (.state_code // "") as $c
  | if $c | test("^(PT|22)") then [if $c | startswith("PT") then "Refused" else "A value was refused" end, (.hint // "" | capture("^(?<code>SYNC-[A-Z]+-[0-9]+)$").code? // empty)] | join(": ")
    else .message // "" end;
def text: tostring | gsub("\u0000"; "") | .[0:2000];

(fromjson? | objects) | (
  if .error_severity then
    # each health check, and the jobs' own connections, would fill the log
    select((.message // "") | test("^connection (received|authenticated):|^connection authorized: user=sync_(ops|backup) ") | not)
    | { at: .timestamp, source: "postgres", message: (said | text), db_role: .user,
        level: (if (.state_code // "") | startswith("PT") then "warn"
                else ({ WARNING: "warn", ERROR: "error", FATAL: "fatal", PANIC: "fatal" }[.error_severity] // (if .error_severity | startswith("DEBUG") then "debug" else "info" end)) end),
        sqlstate: (.state_code | if . == "00000" then null else . end),
        user_id: ((.application_name // "") | capture("^u:(?<id>[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})$").id? // null) }
  elif .ts and .msg then
    { at: .ts, source: "caddy", level: (.level // "info"),
      message: ([.msg, (.error // empty)] | join(": ") | gsub("\\?[^ \"]*"; "") | text),
      http_method: .request.method, http_path: (.request.uri | if . then split("?")[0][0:500] else null end),
      http_status: .status, duration_ms: (.duration | if type == "number" then . * 1000 | round else null end),
      ip: (.request.client_ip // .request.remote_ip | if . and test("^[0-9a-f.:]+$") then . else null end) }
  else empty end)
| select(.at)
