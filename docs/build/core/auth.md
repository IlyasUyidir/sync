# Sign-in, sessions, users

Touches: `features/close.md`

SQL: `core_auth`, `core_users`, `core_sysadmin_bootstrap`, `core_login_guard`

## C1 Sign-in and sessions

- C1.1: Passwords are stored as `crypt(password, gen_salt('bf', 12))` (pgcrypto bcrypt, cost 12).
- C1.2: A password is 12 to 72 bytes of UTF-8; over 72 is refused, never truncated (`SYNC-AUTH-06`).
- C1.3: A password must differ from the email (`SYNC-AUTH-06`).
- C1.4: Unknown email and wrong password return the same code and message: `SYNC-AUTH-01`.
- C1.5: Failure counters live in `core.login_guard`: one row per (lower(email), IP) and one per email with IP `0.0.0.0`; each failure counts in both.
- C1.6: Lock when the (email, IP) row reaches 5 failures within 15 minutes, or the email row reaches 20 failures within 15 minutes.
- C1.7: A lock locks the email for 15 minutes from the last counted failure; refusal `SYNC-AUTH-02`, whose message gives the end time. A lock set by the (email, IP) row holds for that IP; one set by the email row holds for every IP but the user's known addresses (C1.51).
- C1.8: Attempts during a lock are refused and change no counter.
- C1.9: Locks are decided from `core.login_guard` only, never by counting `core.audit_log` rows.
- C1.10: Only `core.login` writes `core.login_guard`.
- C1.11: A successful sign-in deletes that email's `core.login_guard` rows.
- C1.12: `core.login` never raises on failure: it writes the audit row, sets `response.status` to 401 and returns the error body `{code, message, hint}` normally. GUARD: a raised error rolls back the function's own audit row.
- C1.13: On success, if the request's `__Host-sync_rt` cookie matches an active session, that session is revoked with reason `superseded` before the new session is created; a cookie that matches nothing is ignored.
- C1.14: On success `core.login` creates a `core.session` row, returns the access token in the body and sets the refresh cookie.
- C1.15: Access token: HS256 JWT, claims `role`, `sub` (user id), `sid` (session id), `exp`; valid 10 minutes.
- C1.16: The access token is signed in SQL by `core.jwt_sign(claims)` with pgcrypto `hmac`.
- C1.17: Refresh token: 32 random bytes in cookie `__Host-sync_rt`, `HttpOnly; Secure; SameSite=Strict; Path=/`; only its SHA-256 is stored, in `core.session.refresh_hash`.
- C1.18: The cookie is set with `set_config('response.headers', '[{"Set-Cookie": "__Host-sync_rt=…; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=…"}]', true)` and read with `current_setting('request.cookies', true)::json ->> '__Host-sync_rt'`.
- C1.19: The JWT secret is the single row of `core.jwt_key (id = 1, secret)`, readable only by `sync_engine`, row security forced, written by `migrate` from the Docker secret file, as `sync_owner`, which has an INSERT policy and no SELECT policy on it; PostgREST reads the same file. GUARD: never a database setting, because any role can read a setting with `current_setting()` and sign itself a token. `sync_backup` can read it too, through `pg_read_all_data` (R.25); backups leave its data out, and that role's password is kept like the key.
- C1.20: Active session = `revoked_at is null and expires_at > now() and last_refresh_at > now() - interval '30 minutes'`.
- C1.21: `core.session.expires_at` = `created_at` + 10 hours.
- C1.22: `core.refresh` requires request header `Sync-Client: web` (read from `request.headers`); without it → refused (`SYNC-AUTH-04`).
- C1.23: `core.refresh` reads the cookie and succeeds only while the session is active.
- C1.24: `core.refresh` loads the session row `FOR UPDATE`.
- C1.25: On success `core.refresh` rotates the refresh token: the old hash moves to `prev_refresh_hash`, `rotated_at` = now, new hash in `refresh_hash`, new cookie set, `last_refresh_at` = now, new access token returned.
- C1.26: Grace: a token equal to `prev_refresh_hash` within 10 seconds of `rotated_at` gets a new access token for the same session, with no rotation and no cookie. A token within the grace of a session that is no longer active gets the refusal and no `refresh_reuse` row.
- C1.27: A token equal to `prev_refresh_hash` after the grace revokes the whole session (`refresh_reuse`) and returns 401 (`SYNC-AUTH-04`).
- C1.28: Any other refresh refusal (expired, idle, unknown) returns 401 (`SYNC-AUTH-04`).
- C1.29: `core.check_request()` runs before every request (PostgREST pre-request).
- C1.30: `core.check_request` step 1: no token → allow only `login`, `refresh`, `logout` (path from `request.path`).
- C1.31: `core.check_request` step 2: read `request.jwt.claims`; load the session by `sid`; require session active, user active, user role = claim role; else `SYNC-AUTH-03`.
- C1.32: `core.check_request` step 3: session `must_change_password` → allow only `change_password` and `logout`; else `SYNC-AUTH-05`.
- C1.33: `core.check_request` step 4: set `application_name` to `u:<user id>` for the transaction.
- C1.34: Revocation reason `logout`: `core.logout` revokes the current session.
- C1.35: Revocation reason `password_change`: a password change revokes the user's other sessions. This and C1.36 to C1.38 hold against a sign-in that is running at the same time: `core.login` re-reads the user under lock before it creates the session, and refuses with `SYNC-AUTH-01` when the password, role or active state changed.
- C1.36: Revocation reason `password_reset`: a reset by the sysadmin revokes all the user's sessions.
- C1.37: Revocation reason `role_change`: a role change revokes all the user's sessions.
- C1.38: Revocation reason `deactivated`: a deactivation revokes all the user's sessions.
- C1.39: Revocation reason `admin`: the sysadmin revokes one session that is not yet revoked, idle or expired ones included.
- C1.40: Revocation reasons `refresh_reuse` (C1.27) and `superseded` (C1.13).
- C1.41: A new user, or a user whose password the sysadmin reset, has `must_change_password = true`; the session copies the flag.
- C1.42: `core.change_password(old, new)` requires the old password; the new one must differ from the old one.
- C1.43: Audited in category `security`: sign-in success, sign-in failure, lock, logout, password change, session revoked, refresh reuse. Revocations that come with another change (password change and reset, role change, deactivation, a new sign-in in the same browser) are recorded in the audit row of that change, with their reason and count.
- C1.44: Routine refreshes are not audited; `core.session.last_refresh_at` records them.
- C1.45: `core.login(email, password)`: caller `anon`; returns `{access_token, expires_in, user}` or 401.
- C1.46: `core.refresh()`: caller `anon` (cookie); returns `{access_token, expires_in}` or 401.
- C1.47: `core.logout()`: caller `anon` (cookie) or any signed-in user; returns nothing.
- C1.48: `core.change_password(old, new)`: caller any signed-in user; returns nothing.
- C1.49: `core.whoami()`: caller any signed-in user; returns user, role, today, demo flag.
- C1.50: The IP of an (email, IP) row is the address's key: an IPv6 address counts by its /64 network, which one subscriber holds whole; an IPv4 address by itself; `::` when unknown. Audit rows keep the full address.
- C1.51: An address is known for a user when the user signed in from it (same key, C1.50) in the last 30 days, by `core.session.created_at`. The email-wide lock does not refuse a known address; its own (email, IP) limit still holds. So a stranger who knows an email cannot shut its owner out of the places they work from.
- C1.52: `make rotate-jwt` changes the JWT secret: a new secret file, `core.jwt_key` updated in one transaction over the superuser connection of `migrate`, then `api` restarted. Access tokens signed with the old key are refused (401) and the UI refreshes; sessions survive, since a refresh token is not a JWT. Used after a leak of the key or of a backup role password (C1.19).

## C2 Users and roles

- C2.1: No user is ever deleted.
- C2.2: The sysadmin creates users with a temporary password, sets one role, deactivates and reactivates, resets passwords, lists and revokes sessions, reads the security log.
- C2.3: A role change and a deactivation need a reason (audited) and revoke all the user's sessions.
- C2.4: The sysadmin cannot change their own role or deactivate themselves (`SYNC-USR-01`).
- C2.5: At least one active sysadmin always exists (`SYNC-USR-02`).
- C2.6: The `system` user cannot sign in (`password_hash = '!'`), cannot be edited (`SYNC-USR-03`), and writes only AN drafts (F8).
- C2.7: Two accounts held by one person are allowed; each user change is audited.
- C2.8: Security log = audit rows in categories `security` and `admin` plus permission denials from `ops.tech_log`, exposed as `core.v_security_log` with a suspicious flag. The view is created by the `ops` migration, which holds `ops.tech_log`.
- C2.9: Suspicious = 3 or more sign-in failures within 15 minutes for one email or one IP; any refresh reuse; any permission denial.
- C2.10: The drafts of a deactivated maker stay; another accountant may discard them (audited); while the maker is active, nobody else may.
- C2.11: `core.user_create(email, full_name, role, temp_password)`: caller `sysadmin`; returns the new id.
- C2.12: `core.user_set_role(id, role, reason)`: caller `sysadmin`.
- C2.13: `core.user_set_active(id, active, reason)`: caller `sysadmin`.
- C2.14: `core.user_reset_password(id, temp_password)`: caller `sysadmin`.
- C2.15: `core.session_list(user_id)` and `core.session_revoke(id)`: caller `sysadmin`.
- C2.16: `core.app_user.email` is unique on `lower(email)`.
- C2.17: Functions lock user rows with `FOR NO KEY UPDATE`, never `FOR UPDATE`. GUARD: every audit row refers to its user; a full lock on the user and the audit lock would wait for each other.
- C2.18: The first sysadmin of a new installation is added by `make admin EMAIL=… NAME='…'`, which asks for a temporary password without echo and calls `core.sysadmin_bootstrap(email, full_name, temp_password)` over the superuser connection of the `migrate` service; no role holds EXECUTE on it. Refused while an active sysadmin exists (`SYNC-USR-04`); the password follows C1.2 and C1.3; the user has `must_change_password = true` (C1.41); one `admin` audit row with the system user as actor. Two runs at the same moment add one sysadmin. Email, name and password never appear on a command line.

## Error codes

Code · HTTP · message.

- SYNC-AUTH-01 · 401 · Email or password is wrong
- SYNC-AUTH-02 · 401 · Locked after failed attempts, until hh:mm
- SYNC-AUTH-03 · 401 · Session ended, sign in again
- SYNC-AUTH-04 · 401 · Refresh refused (expired, idle, reused)
- SYNC-AUTH-05 · 403 · Change your password first
- SYNC-AUTH-06 · 422 · Password must be 12 to 72 bytes and differ from the email
- SYNC-USR-01 · 409 · You can't change your own role or deactivate yourself
- SYNC-USR-02 · 409 · At least one active sysadmin is required
- SYNC-USR-03 · 409 · The system user can't be changed
- SYNC-USR-04 · 409 · A sysadmin already exists; add users from the Users screen

## Tests

- [C1-1] correct login returns an access token whose role equals the user's role and whose expiry is at most 10 minutes, and sets a cookie that is HttpOnly, Secure and SameSite=Strict.
- [C1-2] 5 wrong passwords from one IP then the right one → refused; 6 `security` rows exist.
- [C1-3] deactivating a user makes their current access token fail on the next request.
- [C1-4] no column holds a plain password or a plain refresh token.
- [C1-5] without a token, only `login`, `refresh` and `logout` can be called.
- [C1-6] an old refresh token works once more within 10 seconds without rotating; after 10 seconds it revokes the session and writes one `refresh_reuse` row.
- [C1-7] refresh after 30 idle minutes, or 10 hours after sign-in → refused.
- [C1-8] a password over 72 bytes (e.g. 80) → refused with `SYNC-AUTH-06`.
- [C1-9] a session that must change its password can call only `change_password` and `logout`.
- [C1-10] after logout, the session's access token fails on the next request.
- [C1-11] the signed token matches the RFC 7515 HS256 test vectors and PostgREST accepts it.
- [C1-12] no app role can read the JWT secret, from a table or from a database setting.
- [C1-13] 5 failures from another IP do not lock the user's own IP; 20 from anywhere do.
- [C1-14] signing in again in the same browser revokes the previous session; its access token fails on the next request.
- [C1-15] two concurrent `refresh()` calls with the same token → both return an access token for the same session; exactly one rotation happens.
- [C1-16] during a lock, the right password → `SYNC-AUTH-02` with the end time, and the failure counters do not change.
- [C1-17] an unknown email and a wrong password return the same code and message.
- [C1-18] `refresh()` without header `Sync-Client: web` → refused.
- [C2-1] Sysadmin reading `core.entry` → permission denied.
- [C2-2] a role change writes one audit row with the role before and after and the reason.
- [C2-3] Sysadmin changing their own role → refused.
- [C2-4] deactivating the last active Sysadmin → refused.
- [C2-5] a role change revokes every session of that user; their current access token fails on the next request.
- [C2-6] the `system` user cannot sign in.
- [C2-7] the Sysadmin creating a Finance manager account writes one `admin` audit row that the Auditor can read.
- [C2-8] a deactivated maker's drafts stay; another accountant can discard them (audited); while the maker is active, another accountant's discard → refused.
- [C2-9] a Finance manager's password is reset while their validation runs → the validation commits whole; the manager's next request → `SYNC-AUTH-03`.
- [C2-10] the only active Sysadmin changing their own role or deactivating themselves → `SYNC-USR-01`, not `SYNC-USR-02`.
- [C2-11] two Sysadmins deactivating each other at the same moment, 300 times → no deadlock; at least one active Sysadmin each time.
- [C2-12] a user edits a draft while the Sysadmin resets their password → both succeed; two Sysadmins resetting each other at the same moment → both succeed.
- [C2-13] in `core.v_security_log`: the third sign-in failure within 15 minutes for one email, a refresh reuse and a permission denial are suspicious; two failures are not; the Sysadmin reads it, other roles cannot.
- [C2-14] every user role reads `core.user_directory`; it shows no other column of `core.app_user`.
- [C2-15] `core.sysadmin_bootstrap` with an active sysadmin → `SYNC-USR-04`; called by an app role → permission denied; with none active: a short password → refused; then one active sysadmin with `must_change_password`, one `admin` audit row by the system user; a second run → `SYNC-USR-04`.
- [C1-19] a sign-in with the old password that runs while a reset commits → refused; the user has no live session after the reset.
- [C1-20] the old refresh token replayed within 10 seconds on an idle session → refused, no `refresh_reuse` row.
- [C1-21] the Sysadmin revokes an idle session → revoked with reason `admin`, one `security` row.
- [C1-22] `sync_owner` inserts the key row once; a second insert does nothing; `sync_owner` reads no row of `core.jwt_key`.
- [C1-23] five failures from five addresses of one IPv6 /64 → locked for any address of it, not for the next /64; after 20 failures elsewhere, the email is locked for a new address and not for the one the user signed in from; five failures there still lock it; an address last used 31 days ago is not known.
- [C1-24] after `make rotate-jwt`, a token signed with the old key → 401; the same browser refreshes and goes on; signing in again works.
