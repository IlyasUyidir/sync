import type { ReactNode } from 'react';
import { showBar } from '../bar';
import { Menu } from '../components/Menu';
import { CalendarIcon, ChevronIcon, SearchIcon } from '../icons';
import './header.css';

type Periods = { options: { value: string; label: string }[]; value: string; onPick: (value: string) => void };

/** Without `period`, no period button: a page that reads no books (F1.23). `figures`: the pair of figures some screens show
 * before the tools (Journal's debit and credit). `periods`: the ones the button chooses from. */
type Props = { title: string; headline: string; period?: string | undefined; periods?: Periods; figures?: ReactNode };

export function Header({ title, headline, period, periods, figures }: Props) {
  return (
    <header className="header">
      <h1 className="header-title">{title}</h1>
      <p className="header-headline">{headline}</p>
      <span className="header-space"></span>
      {figures}
      <div className={figures ? 'header-tools figured' : 'header-tools'}>
        {period === undefined ? null : periods ? (
          <Menu name="Period" className="period" items={periods.options.map((o) => ({ ...o, checked: o.value === periods.value }))} onPick={periods.onPick}><CalendarIcon />{period}<ChevronIcon /></Menu>
        ) : <button type="button" className="period"><CalendarIcon />{period}<ChevronIcon /></button>}
        <button type="button" className="search" title="Search or do anything" aria-label="Search or do anything" onClick={() => { showBar(true); }}>
          <SearchIcon /><span className="search-label">Search</span><kbd>⌘K</kbd>
        </button>
      </div>
    </header>
  );
}

type Figure = { value: ReactNode; label: string };

/** The mockup's pair of figures in a header: one on each side of a round mark. */
export function Pair({ left, right, mark }: { left: Figure; right: Figure; mark: ReactNode }) {
  return (
    <div className="pair">
      <div className="pair-left"><div className="pair-value">{left.value}</div><div className="pair-label">{left.label}</div></div>
      {mark}
      <div><div className="pair-value">{right.value}</div><div className="pair-label">{right.label}</div></div>
    </div>
  );
}
