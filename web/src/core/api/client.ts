// P8.5, P2.8: every call is POST /api/rpc/<name>, in the function's schema; the access token lives in memory (F1.2).
export type Schema = 'core' | 'inbox' | 'inv' | 'bank' | 'tva' | 'rep' | 'close' | 'home' | 'cmd';

export class ApiError extends Error {
  constructor(readonly status: number, readonly code: string, message: string) {
    super(message);
  }
}

let token: string | null = null;

export function setToken(t: string | null): void {
  token = t;
}

export function hasToken(): boolean {
  return token !== null;
}

export async function rpc<T>(schema: Schema, name: string, args: Record<string, unknown> = {}): Promise<T> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    'Accept-Profile': schema,
    'Content-Profile': schema,
  };
  if (token) headers.Authorization = `Bearer ${token}`;
  const res = await fetch(`/api/rpc/${name}`, {
    method: 'POST', headers, body: JSON.stringify(args), credentials: 'same-origin',
  });
  const text = await res.text();
  const body: unknown = text ? parseJson(text) : null;
  if (!res.ok) {
    const e = (body ?? {}) as { code?: string; message?: string };
    throw new ApiError(res.status, e.code ?? '', e.message ?? res.statusText);
  }
  return body as T;
}

type Reviver = (key: string, value: unknown, context?: { source?: string }) => unknown;

/** P8.3: a JSON number with decimals (an amount, 6790.20), or too large to be exact, stays the text the database wrote;
 * counts stay numbers. A whole amount (0) reads as a number until P8.9's types bind amounts by field: test for null,
 * never for a falsy value. */
export function parseJson(text: string): unknown {
  const reviver: Reviver = (_key, value, context) =>
    typeof value === 'number' && context?.source !== undefined && (/[.eE]/.test(context.source) || !Number.isSafeInteger(value))
      ? context.source : value;
  return JSON.parse(text, reviver as (this: unknown, key: string, value: unknown) => unknown);
}
