import { act, createElement } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, expect, it, vi } from 'vitest';
import { useRun } from './parts';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
afterEach(() => { vi.unstubAllGlobals(); document.body.replaceChildren(); });

function CardOf({ name }: { name: string }) {
  const { busy, run, refused } = useRun([name]);
  const r = refused(name);
  return createElement('button', { id: name, disabled: busy, onClick: () => { run(name, [() => Promise.reject(new Error('gone'))]); } }, r ? r.sentence : 'nothing');
}

it('F1.13 a refusal stays with the card that acted, beside others', async () => {
  const box = document.body.appendChild(document.createElement('div'));
  const root = createRoot(box);
  await act(async () => { root.render([createElement(CardOf, { key: 'a', name: 'a' }), createElement(CardOf, { key: 'b', name: 'b' })]); await Promise.resolve(); });
  await act(async () => { document.getElementById('b')?.click(); await new Promise((r) => { setTimeout(r, 30); }); });
  expect(document.getElementById('b')?.textContent).toMatch(/No answer/);
  expect(document.getElementById('a')?.textContent).toBe('nothing');
  await act(async () => { document.getElementById('a')?.click(); await new Promise((r) => { setTimeout(r, 30); }); });
  expect(document.getElementById('a')?.textContent).toMatch(/No answer/);
  expect(document.getElementById('b')?.textContent).toBe('nothing');
  await act(async () => { root.unmount(); await Promise.resolve(); });
});
