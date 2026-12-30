import { Document, Font, Page, StyleSheet, Text, View, pdf } from '@react-pdf/renderer';
import type { ReactElement, ReactNode } from 'react';
import bold from '@ibm/plex-sans/fonts/complete/woff/IBMPlexSans-SemiBold.woff?url';
import sans from '@ibm/plex-sans/fonts/complete/woff/IBMPlexSans-Regular.woff?url';
import arabic from '@ibm/plex-sans-arabic/fonts/complete/woff/IBMPlexSansArabic-Regular.woff?url';
import arabicBold from '@ibm/plex-sans-arabic/fonts/complete/woff/IBMPlexSansArabic-SemiBold.woff?url';
import mono from '@ibm/plex-mono/fonts/complete/woff/IBMPlexMono-Regular.woff?url';
import { period, shown, short, type Doc, type Stamp, type Table } from './doc';
import { formatStamp } from '../format';
import { tr } from '../lang';

// F11.1: IBM Plex, in every file.
Font.register({ family: 'Sans', fonts: [{ src: sans }, { src: bold, fontWeight: 600 }] });
Font.register({ family: 'Mono', src: mono });
// a letter the first one lacks comes from the next: a customer's name in Arabic
Font.register({ family: 'Arabic', fonts: [{ src: arabic }, { src: arabicBold, fontWeight: 600 }] });
// no word is cut at the end of a line
Font.registerHyphenationCallback((word) => [word]);

const INK = '#18181B';
const SOFT = '#55534E';
const LINE = '#D6D4CE';

export const s = StyleSheet.create({
  page: { fontFamily: ['Sans', 'Arabic'], fontSize: 8.5, color: INK, paddingTop: 36, paddingBottom: 58, paddingHorizontal: 36 },
  company: { fontSize: 9, color: SOFT },
  title: { fontSize: 17, fontWeight: 600, marginTop: 2 },
  subtitle: { fontSize: 10, color: SOFT, marginTop: 2 },
  note: { marginTop: 8, padding: 6, borderWidth: 1, borderColor: INK, fontSize: 9, fontWeight: 600 },
  name: { fontSize: 11, fontWeight: 600, marginTop: 14, marginBottom: 4 },
  head: { flexDirection: 'row', borderBottomWidth: 1.2, borderColor: INK, paddingVertical: 3, color: SOFT },
  row: { flexDirection: 'row', borderBottomWidth: 0.5, borderColor: LINE, paddingVertical: 2.5 },
  total: { fontWeight: 600, borderBottomWidth: 1.2, borderColor: INK },
  section: { fontWeight: 600 },
  cell: { paddingRight: 6 },
  right: { textAlign: 'right' },
  foot: { position: 'absolute', left: 36, right: 36, bottom: 22, borderTopWidth: 0.5, borderColor: LINE, paddingTop: 4, fontFamily: ['Mono', 'Arabic'], fontSize: 6.5, color: SOFT },
  between: { flexDirection: 'row', justifyContent: 'space-between' },
});

/** F11.3: on every page. */
export function Foot({ stamp }: { stamp: Stamp }) {
  return (
    <View style={s.foot} fixed>
      <View style={s.between}>
        <Text>{tr`Export ${stamp.export_id}, ${formatStamp(stamp.generated_at)}, by ${stamp.user_name}`}</Text>
        <Text render={({ pageNumber, totalPages }) => `${pageNumber} / ${totalPages}`} />
      </View>
      <Text>{tr`${stamp.kind === 'invoice' ? '' : tr`Period: ${period(stamp)}. `}Seal ${stamp.upto_seal}, chain head ${short(stamp.head_hash)}`}</Text>
    </View>
  );
}

const numeric = (kind: string) => kind === 'amount' || kind === 'count';

/** The part of a table that a page holds: its name on the first one, its column titles on each. */
type Part = { table: Table; from: number; to: number };

function Rows({ part: { table, from, to }, named }: { part: Part; named: boolean }) {
  const wide = (i: number) => ({ flexGrow: table.columns[i]?.share ?? 1, flexShrink: 1, flexBasis: 0 });
  return (
    <View>
      {named && from === 0 ? <Text style={s.name}>{table.name}</Text> : <View style={{ height: 12 }} />}
      <View style={s.head}>{table.columns.map((c, i) => <Text key={c.title + String(i)} style={[s.cell, wide(i), numeric(c.kind) ? s.right : {}]}>{c.title}</Text>)}</View>
      {table.rows.slice(from, to).map((r, n) => (
        <View key={n} style={[s.row, r.tone === 'total' ? s.total : r.tone === 'head' ? s.section : {}]} wrap={false}>
          {r.cells.map((v, i) => {
            const words = shown(v, table.columns[i]?.kind ?? 'text');
            return words === '' ? <View key={i} style={[s.cell, wide(i)]} /> : <Text key={i} style={[s.cell, wide(i), numeric(table.columns[i]?.kind ?? '') ? s.right : {}]}>{words}</Text>;
          })}
        </View>
      ))}
    </View>
  );
}

// The engine splits what is too long for a page by going through all that is left, again for each page: 5 000 lines take minutes.
// So the pages are cut here, from the width of an average letter; a page cut too full still flows onto the next.
const LETTER = 4.6;
const LINE_HEIGHT = 11.2;
const ROW = 5.5;

function cut(doc: Doc, width: number, height: number): Part[][] {
  const pages: Part[][] = [[]];
  let left = height - 62 - 30 * (doc.notes?.length ?? 0);
  for (const table of doc.tables) {
    const shares = table.columns.reduce((n, c) => n + c.share, 0);
    const lines = (cells: string[]) => Math.max(1, ...cells.map((v, i) => Math.ceil((v.length * LETTER) / ((width * (table.columns[i]?.share ?? 1)) / shares - 6))));
    const head = 34 + lines(table.columns.map((c) => c.title)) * LINE_HEIGHT;
    // no table starts at the foot of a page
    if (left < head + 3 * (LINE_HEIGHT + ROW)) { pages.push([]); left = height; }
    let from = 0;
    left -= head;
    table.rows.forEach((r, n) => {
      const tall = lines(r.cells.map((v, i) => shown(v, table.columns[i]?.kind ?? 'text'))) * LINE_HEIGHT + ROW;
      if (tall > left && n > from) {
        pages.at(-1)?.push({ table, from, to: n });
        pages.push([]);
        from = n;
        left = height - head;
      }
      left -= tall;
    });
    pages.at(-1)?.push({ table, from, to: table.rows.length });
  }
  return pages;
}

/** One file: its title and properties, with the stamp's. */
export function Sheet({ title, stamp, company, children }: { title: string; stamp: Stamp; company: string; children: ReactNode }): ReactElement {
  return (
    <Document title={title} author={stamp.user_name} creator="Sync" producer="Sync" subject={tr`${company}, export ${stamp.export_id}`} keywords={tr`seal ${stamp.upto_seal}, chain head ${stamp.head_hash ?? tr('empty chain')}`}>
      {children}
    </Document>
  );
}

export async function toPdf(doc: Doc, stamp: Stamp, company: string): Promise<Blob> {
  const landscape = doc.tables.some((t) => t.columns.length > 6);
  const [width, height] = landscape ? [842, 595] : [595, 842];
  return pdf(
    <Sheet title={doc.title} stamp={stamp} company={company}>
      {cut(doc, width - 72, height - 94).map((parts, n) => (
        <Page key={n} size="A4" orientation={landscape ? 'landscape' : 'portrait'} style={s.page}>
          {n > 0 ? null : (
            <View>
              <Text style={s.company}>{company}</Text>
              <Text style={s.title}>{doc.title}</Text>
              {doc.subtitle === '' ? null : <Text style={s.subtitle}>{doc.subtitle}</Text>}
              {(doc.notes ?? []).map((x) => <Text key={x} style={s.note}>{x}</Text>)}
            </View>
          )}
          {parts.map((part) => <Rows key={part.table.name} part={part} named={doc.tables.length > 1} />)}
          <Foot stamp={stamp} />
        </Page>
      ))}
    </Sheet> as Parameters<typeof pdf>[0]).toBlob();
}
