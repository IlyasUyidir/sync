import { useEffect, useRef, useState } from 'react';
import { said, type Said } from '../api/action';
import { rpc, type Schema } from '../api/client';
import { tr } from '../lang';

const WAIT = 350;

export type Check<T> = { answer: T | null; refused: Said | null; fresh: boolean };

/** C7.27, F3.7, F3.24: asks the database about what is typed, once typing pauses, and again after the books were read again;
 * writes nothing. `args`: the call's arguments as text, null while they cannot be sent. An answer to what was typed before
 * stays in view until the new one comes, and says it is not `fresh`. `pause`: how long typing rests before it asks; 0 for what
 * another answer gave. */
export function useCheck<T>(name: string, args: string | null, paused: boolean, schema: Schema = 'core', pause = WAIT): Check<T> {
  const [got, setGot] = useState<{ args: string; answer: T | null; refused: Said | null } | null>(null);
  const asked = useRef(false);
  useEffect(() => {
    if (args === null || paused) return undefined;
    let left = false;
    const wait = asked.current ? pause : 0;
    asked.current = true;
    const t = setTimeout(() => {
      rpc<T>(schema, name, JSON.parse(args) as Record<string, unknown>).then(
        (answer) => { if (!left) setGot({ args, answer, refused: null }); },
        (e: unknown) => { if (!left) setGot({ args, answer: null, refused: said(e, tr('No answer from the server')) }); });
    }, wait);
    return () => { left = true; clearTimeout(t); };
  }, [schema, name, args, paused, pause]);
  return { answer: got?.answer ?? null, refused: got !== null && got.args === args ? got.refused : null, fresh: got !== null && got.args === args };
}
