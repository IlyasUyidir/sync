import { formatStamp } from '../format';

/** Names as the database writes them, as words: login_failure → Login failure. */
export const words = (s: string | null) => (s ? `${s[0]?.toUpperCase() ?? ''}${s.slice(1).replaceAll('_', ' ')}`.replace(/\btva\b/gi, 'TVA') : '');

/** The security events, in words (C1.43, C2.9). */
export const EVENTS: Record<string, string> = {
  login_success: 'Signed in', login_failure: 'Wrong password or email', login_lock: 'Locked after wrong passwords', login_locked: 'Tried while locked', logout: 'Signed out', password_change: 'Changed their password',
  session_revoke: 'Session ended by the administrator', refresh_reuse: 'An old session was used again', permission_denied: 'Refused by the database', refusal: 'Refused',
  user_create: 'User created', user_set_role: 'Role changed', user_set_active: 'User deactivated or reactivated', user_reset_password: 'Password reset',
};

const DONE: Record<string, string> = {
  insert: 'added', add: 'added', update: 'changed', set: 'changed', create: 'created', submit: 'submitted', validate: 'validated', reject: 'sent back', withdraw: 'taken back', discard: 'discarded', regenerate: 'made again',
  reverse: 'reversed', import: 'imported', void: 'voided', match: 'matched', unmatch: 'unmatched', prepare: 'prepared', refresh: 'refreshed', filing: 'filed', dismiss: 'dismissed', restore: 'restored', close: 'closed', reopen: 'reopened',
  open: 'opened', tick: 'ticked', publish: 'published', retire: 'retired', remind: 'reminded', link: 'linked', allocate: 'matched', seed: 'filled in by Sync', start: 'started',
};
/** What was done, as a sentence would end: company_update → Company changed. */
export function done(action: string): string {
  if (EVENTS[action]) return EVENTS[action];
  const parts = action.split('_');
  const last = DONE[parts.at(-1) ?? ''];
  return last ? words([...parts.slice(0, -1), last].join('_')) : words(action);
}

/** A moment as its day and its hour, in Casablanca; `today`: the day is this one. */
export function clock(iso: string, now = new Date().toISOString()): { day: string; time: string; today: boolean } {
  const [day = '', time = ''] = formatStamp(iso).split(' ');
  return { day, time, today: formatStamp(now).startsWith(day) };
}

/** The browser and the machine a session says it is on: Chrome, Mac. */
export function browser(agent: string | null): string {
  if (!agent) return 'Unknown browser';
  const app = /Edg\//.test(agent) ? 'Edge' : /OPR\//.test(agent) ? 'Opera' : /Firefox\//.test(agent) ? 'Firefox' : /Chrome\//.test(agent) ? 'Chrome' : /Safari\//.test(agent) ? 'Safari' : null;
  const on = /iPhone|iPad/.test(agent) ? 'iPhone' : /Android/.test(agent) ? 'Android' : /Mac OS X|Macintosh/.test(agent) ? 'Mac' : /Windows/.test(agent) ? 'Windows' : /Linux/.test(agent) ? 'Linux' : null;
  return app ? [app, on].filter(Boolean).join(', ') : agent.slice(0, 40);
}
