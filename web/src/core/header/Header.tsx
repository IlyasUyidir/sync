import type { ReactNode } from 'react';
import { CalendarIcon, ChevronIcon, SearchIcon } from '../icons';
import './header.css';

/** Without `period`, no period button: a page that reads no books (F1.23). `figures`: the pair of figures some screens show
 * before the tools (Journal's debit and credit). */
type Props = { title: string; headline: string; period?: string | undefined; figures?: ReactNode };

export function Header({ title, headline, period, figures }: Props) {
  return (
    <header className="header">
      <h1 className="header-title">{title}</h1>
      <p className="header-headline">{headline}</p>
      <span className="header-space"></span>
      {figures}
      <div className={figures ? 'header-tools figured' : 'header-tools'}>
        {period === undefined ? null : <button type="button" className="period"><CalendarIcon />{period}<ChevronIcon /></button>}
        <button type="button" className="search" title="Search or do anything" aria-label="Search or do anything">
          <SearchIcon /><span className="search-label">Search</span><kbd>⌘K</kbd>
        </button>
      </div>
    </header>
  );
}

type Figure = { value: string; label: string };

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
