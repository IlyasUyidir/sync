export type Link = { n: number; upto: number; x: number; y: number };
export type Join = { x: number; y: number; down: boolean };
const [ACROSS, MOST] = [14, 70];

/** The chain as a snake of at most 70 rings: each is one link, or as many as it takes for a long one. Places are shares of the width, and rows. */
export function snake(links: number): { each: number; rings: Link[]; joins: Join[] } {
  const each = Math.max(1, Math.ceil(links / MOST));
  const count = Math.ceil(links / each);
  const at = (i: number) => { const row = Math.floor(i / ACROSS); const c = i % ACROSS; return { x: row % 2 ? ACROSS - 1 - c : c, y: row }; };
  const rings = Array.from({ length: count }, (_, i) => ({ n: i, upto: Math.min(links, (i + 1) * each), ...at(i) }));
  const joins = rings.slice(0, -1).map((r, i) => { const next = at(i + 1); return next.y > r.y ? { x: r.x, y: r.y, down: true } : { x: Math.min(r.x, next.x), y: r.y, down: false }; });
  return { each, rings, joins };
}
/** What a ring says after a check; `bad`: the place of the first link that does not follow, 0 when the chain holds. */
export const said = (r: Link, each: number, checked: boolean, bad: number): 'holds' | 'broken' | 'unknown' => (!checked ? 'unknown' : bad === 0 || r.upto < bad ? 'holds' : r.upto - each < bad ? 'broken' : 'unknown');
