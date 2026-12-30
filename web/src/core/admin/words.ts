import { formatStamp } from '../format';
import { msg, tr } from '../lang';

/** Names as the database writes them, as words: login_failure → Login failure. */
export const words = (s: string | null) => (s ? tr(`${s[0]?.toUpperCase() ?? ''}${s.slice(1).replaceAll('_', ' ')}`.replace(/\btva\b/gi, 'TVA')) : '');

/** The security events, in words (C1.43, C2.9). */
export const EVENTS: Record<string, string> = {
  login_success: msg('Signed in'), login_failure: msg('Wrong password or email'), login_lock: msg('Locked after wrong passwords'), login_locked: msg('Tried while locked'), logout: msg('Signed out'), password_change: msg('Changed their password'),
  session_revoke: msg('Session ended by the administrator'), refresh_reuse: msg('An old session was used again'), permission_denied: msg('Refused by the database'), refusal: msg('Refused'),
  user_create: msg('User created'), user_set_role: msg('Role changed'), user_set_active: msg('User deactivated or reactivated'), user_reset_password: msg('Password reset'),
};

const DONE: Record<string, string> = {
  insert: msg('{0} added'), add: msg('{0} added'), update: msg('{0} changed'), set: msg('{0} changed'), create: msg('{0} created'), submit: msg('{0} submitted'), validate: msg('{0} validated'), reject: msg('{0} sent back'),
  withdraw: msg('{0} taken back'), discard: msg('{0} discarded'), regenerate: msg('{0} made again'), reverse: msg('{0} reversed'), import: msg('{0} imported'), void: msg('{0} voided'), match: msg('{0} matched'), unmatch: msg('{0} unmatched'),
  prepare: msg('{0} prepared'), refresh: msg('{0} refreshed'), filing: msg('{0} filed'), dismiss: msg('{0} dismissed'), restore: msg('{0} restored'), close: msg('{0} closed'), reopen: msg('{0} reopened'), open: msg('{0} opened'), tick: msg('{0} ticked'),
  publish: msg('{0} published'), retire: msg('{0} retired'), remind: msg('{0} reminded'), link: msg('{0} linked'), allocate: msg('{0} matched'), seed: msg('{0} filled in by Sync'), start: msg('{0} started'),
};
/** What was done, as a sentence would end: company_update → Company changed. */
export function done(action: string): string {
  const event = EVENTS[action];
  if (event) return tr(event);
  const parts = action.split('_');
  const last = DONE[parts.at(-1) ?? ''];
  if (!last) return words(action);
  const said = tr(last, words(parts.slice(0, -1).join('_'))).replace(/^[ :]+/, '');
  return `${said[0]?.toUpperCase() ?? ''}${said.slice(1)}`;
}

/** A moment as its day and its hour, in Casablanca; `today`: the day is this one. */
export function clock(iso: string, now = new Date().toISOString()): { day: string; time: string; today: boolean } {
  const [day = '', time = ''] = formatStamp(iso).split(' ');
  return { day, time, today: formatStamp(now).startsWith(day) };
}

/** The browser and the machine a session says it is on: Chrome, Mac. */
export function browser(agent: string | null): string {
  if (!agent) return tr('Unknown browser');
  const app = /Edg\//.test(agent) ? 'Edge' : /OPR\//.test(agent) ? 'Opera' : /Firefox\//.test(agent) ? 'Firefox' : /Chrome\//.test(agent) ? 'Chrome' : /Safari\//.test(agent) ? 'Safari' : null;
  const on = /iPhone|iPad/.test(agent) ? 'iPhone' : /Android/.test(agent) ? 'Android' : /Mac OS X|Macintosh/.test(agent) ? 'Mac' : /Windows/.test(agent) ? 'Windows' : /Linux/.test(agent) ? 'Linux' : null;
  return app ? [app, on].filter(Boolean).join(', ') : agent.slice(0, 40);
}
