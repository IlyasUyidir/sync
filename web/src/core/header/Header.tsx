import { useState, type ReactNode } from 'react';
import { useRpc } from '../api/useRpc';
import { showBar } from '../bar';
import { Menu } from '../components/Menu';
import { monthYear, type IsoDate } from '../format';
import { CalendarIcon, ChevronIcon, SearchIcon } from '../icons';
import { openMonth } from '../month';
import './header.css';
import { tr } from '../lang';

type Periods = { options: { value: string; label: string }[]; value: string; onPick: (value: string) => void };

/** Without `period`, no period button: a page that reads no books (F1.23). `figures`: the pair of figures some screens show
 * before the tools (Journal's debit and credit). `periods`: the ones the button chooses from; `month`: any month of the books;
 * neither: the screen shows today, and a month opens in the Journal (F3.27). `tools`: a screen's own, beside Search. */
type Props = { title: string; headline: string; period?: string | undefined; periods?: Periods; month?: { value: IsoDate; onPick: (month: IsoDate) => void }; figures?: ReactNode; tools?: ReactNode };

export function Header({ title, headline, period, periods, month, figures, tools }: Props) {
  return (
    <header className="header">
      <h1 className="header-title">{title}</h1>
      <p className="header-headline">{headline}</p>
      <span className="header-space"></span>
      {figures}
      <div className={figures ? 'header-tools figured' : 'header-tools'}>
        {period === undefined ? null : periods ? (
          <Menu name={tr('Period')} className="period" items={periods.options.map((o) => ({ ...o, checked: o.value === periods.value }))} onPick={periods.onPick}><CalendarIcon />{period}<ChevronIcon /></Menu>
        ) : <Months period={period} month={month} />}
        {tools}
        <button type="button" className="search" title={tr('Search or do anything')} aria-label={tr('Search or do anything')} onClick={() => { showBar(true); }}>
          <SearchIcon /><span className="search-label">{tr('Search')}</span><kbd>⌘K</kbd>
        </button>
      </div>
    </header>
  );
}

/** F3.27: the months of the books, asked for as the list opens. */
function Months({ period, month }: { period: string; month: Props['month'] }) {
  const [asked, setAsked] = useState(false);
  const months = useRpc<IsoDate[]>('core', 'months', asked ? undefined : null) ?? [];
  return (
    <Menu name={tr('Period')} className="period" onOpen={() => { setAsked(true); }} {...(month ? {} : { note: tr('Open in the Journal') })}
      items={months.map((m) => ({ value: m, label: monthYear(m), ...(month ? { checked: m.slice(0, 7) === month.value.slice(0, 7) } : {}) }))}
      onPick={(m) => { (month?.onPick ?? openMonth)(m as IsoDate); }}><CalendarIcon />{period}<ChevronIcon /></Menu>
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
