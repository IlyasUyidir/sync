/** Names as the database writes them, as words: login_failure → Login failure. */
export const words = (s: string | null) => (s ? `${s[0]?.toUpperCase() ?? ''}${s.slice(1).replaceAll('_', ' ')}` : '');

/** The security events, in words (C1.43, C2.9). */
export const EVENTS: Record<string, string> = {
  login_success: 'Signed in', login_failure: 'Wrong password or email', login_lock: 'Locked after wrong passwords', login_locked: 'Tried while locked', logout: 'Signed out', password_change: 'Changed their password',
  session_revoke: 'Session ended by the administrator', refresh_reuse: 'An old session was used again', permission_denied: 'Refused by the database', refusal: 'Refused',
  user_create: 'User created', user_set_role: 'Role changed', user_set_active: 'User deactivated or reactivated', user_reset_password: 'Password reset',
};
