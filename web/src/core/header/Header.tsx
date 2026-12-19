import { CalendarIcon, ChevronIcon, SearchIcon } from '../icons';
import './header.css';

/** Without `period`, no period button: a page that reads no books (F1.23). */
type Props = { title: string; headline: string; period?: string | undefined };

export function Header({ title, headline, period }: Props) {
  return (
    <header className="header">
      <h1 className="header-title">{title}</h1>
      <p className="header-headline">{headline}</p>
      <span className="header-space"></span>
      <div className="header-tools">
        {period === undefined ? null : <button type="button" className="period"><CalendarIcon />{period}<ChevronIcon /></button>}
        <button type="button" className="search" title="Search or do anything" aria-label="Search or do anything">
          <SearchIcon /><span className="search-label">Search</span><kbd>⌘K</kbd>
        </button>
      </div>
    </header>
  );
}
