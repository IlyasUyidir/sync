// P8.7, F1.5: the queries kept for the screen while the books are read again, each answer let through when the test says.
import { act, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

type Call = { name: string; account: string | undefined; answer: (v: string) => Promise<void> };
const api = vi.hoisted(() => ({ calls: [] as unknown[], epoch: 1 }));
const calls = api.calls as Call[];
vi.mock('./client', async (original) => ({
  ...await original<typeof import('./client')>(),
  currentEpoch: () => api.epoch,
  rpc: (_schema: string, name: string, args?: { account: string }) => new Promise((resolve) => {
    api.calls.push({ name, account: args?.account, answer: (v: string) => act(async () => { resolve(v); }) });
  }),
}));

const { invalidate, isReading, reread, useRpc } = await import('./useRpc');

const Lines = ({ account }: { account: string }) => <p>{useRpc<string>('core', 'journal_lines', { account }) ?? '…'}</p>;
const Month = () => <p>{useRpc<string>('core', 'journal_month') ?? '…'}</p>;

let unmount: () => Promise<void> = () => Promise.resolve();
function open() {
  const el = document.createElement('div');
  const root = createRoot(el);
  unmount = () => act(async () => { root.unmount(); });
  return { show: (n: ReactNode) => act(async () => { root.render(n); }), text: () => [...el.querySelectorAll('p')].map((p) => p.textContent) };
}
const startReread = () => act(async () => { void reread(); });
const call = (i: number) => {
  const c = calls.at(i);
  if (!c) throw new Error(`no call ${i}`);
  return c;
};

beforeEach(() => { calls.length = 0; api.epoch = 1; });
afterEach(async () => {
  await unmount();
  await act(async () => { invalidate(); });
});

describe('useRpc', () => {
  test('P8.7 a query asked again during a read keeps its newer answer when the older read ends', async () => {
    const s = open();
    await s.show(<Lines account="71" />);
    await call(0).answer('71 first');
    await startReread();
    const old = call(1);
    await s.show(<Lines account="61" />);
    await call(-1).answer('61');
    await s.show(<Lines account="71" />);
    await call(-1).answer('71 new');
    await old.answer('71 old');
    expect([s.text(), isReading()]).toEqual([['71 new'], false]);
  });

  test('P8.3, P8.7 a query first asked for during a read shows with the read\'s answers, never beside the old figures', async () => {
    const s = open();
    await s.show(<><Month /><Lines account="71" /></>);
    await call(0).answer('month old');
    await call(1).answer('71 old');
    await startReread();
    const [month, lines] = [call(2), call(3)];
    await s.show(<><Month /><Lines account="61" /></>);
    await call(-1).answer('61 new');
    expect(s.text()).toEqual(['month old', '…']);
    await month.answer('month new');
    await lines.answer('71 new');
    expect(s.text()).toEqual(['month new', '61 new']);
  });

  test('P8.7 two components ask one function with different arguments: one fetch each, both kept', async () => {
    const s = open();
    await s.show(<><Lines account="61" /><Lines account="71" /></>);
    await call(0).answer('61');
    await call(1).answer('71');
    expect([s.text(), calls.length]).toEqual([['61', '71'], 2]);
  });

  test('P8.7 a query with arguments that nothing shows any more is not read again', async () => {
    const s = open();
    await s.show(<Lines account="61" />);
    await call(0).answer('61');
    await s.show(<Lines account="71" />);
    await call(1).answer('71');
    await startReread();
    expect(calls.slice(2).map((c) => c.account)).toEqual(['71']);
    await call(2).answer('71 again');
    expect(s.text()).toEqual(['71 again']);
  });

  test('F1.5 a read of the session before does not keep the new one waiting, and its answers change nothing', async () => {
    const s = open();
    await s.show(<Lines account="61" />);
    await call(0).answer('before');
    await startReread();
    const old = call(1);
    await unmount();
    api.epoch = 2;
    await act(async () => { invalidate(); });
    const next = open();
    await next.show(<Lines account="61" />);
    await call(-1).answer('now');
    expect([next.text(), isReading()]).toEqual([['now'], false]);
    await old.answer('late');
    expect([next.text(), isReading()]).toEqual([['now'], false]);
  });
});
