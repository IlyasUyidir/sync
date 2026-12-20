// F1.1, C1.2: the sign-in and new-password forms send what was typed, whole, once.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, expect, test, vi } from 'vitest';
import { auth } from '../session/session';
import { ChangeForm, SignInForm } from './SignIn';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

let done: (() => void) | undefined;
afterEach(() => { done?.(); done = undefined; vi.restoreAllMocks(); });

async function render(node: React.ReactNode) {
  const el = document.createElement('div');
  document.body.append(el);
  const root = createRoot(el);
  await act(async () => { root.render(node); });
  done = () => { act(() => { root.unmount(); }); el.remove(); };
  return el;
}

function type(input: HTMLInputElement | null, value: string) {
  if (!input) throw new Error('no input');
  const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
  act(() => { set?.call(input, value); input.dispatchEvent(new Event('input', { bubbles: true })); });
}

test('C1.2 F1.1 no field cuts what is typed: a long address the directory accepted is sent whole', async () => {
  const signIn = vi.spyOn(auth, 'signIn').mockResolvedValue(undefined);
  const el = await render(<SignInForm reason={null} />);
  const email = `${'a'.repeat(59)}@${'b'.repeat(59)}.${'c'.repeat(59)}.ma`;
  expect(email.length).toBeGreaterThan(180);
  type(el.querySelector('#email'), email);
  type(el.querySelector('#password'), 'right password');
  await act(async () => { el.querySelector('form')?.requestSubmit(); });
  expect(signIn).toHaveBeenCalledWith(email, 'right password');
  for (const id of ['#email', '#password']) expect(el.querySelector<HTMLInputElement>(id)?.maxLength).toBe(-1);
});

test('C1.2 the new password is counted in bytes, as the database counts it, and never cut', async () => {
  const el = await render(<ChangeForm reason={null} />);
  expect(el.querySelector('label[for="new"]')?.textContent).toBe('New password, 12 to 72 bytes');
  for (const id of ['#old', '#new']) expect(el.querySelector<HTMLInputElement>(id)?.maxLength).toBe(-1);
});

test('F1.1 a second submit while the change is on its way sends nothing more', async () => {
  let finish: () => void = () => undefined;
  const change = vi.spyOn(auth, 'changePassword').mockImplementation(() => new Promise<void>((r) => { finish = r; }));
  const el = await render(<ChangeForm reason={null} />);
  type(el.querySelector('#old'), 'old password!!');
  type(el.querySelector('#new'), 'new password!!');
  await act(async () => { el.querySelector('form')?.requestSubmit(); });
  await act(async () => { el.querySelector('form')?.requestSubmit(); });
  expect(change).toHaveBeenCalledTimes(1);
  await act(async () => { finish(); });
});
