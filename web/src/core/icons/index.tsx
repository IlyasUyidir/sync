// P9.4: the mockup's inline SVGs, paths unchanged; colours come from CSS (P9.2).
import type { ReactNode } from 'react';

type Props = { size: number; stroke: string; children: ReactNode; join?: boolean };

function Stroke({ size, stroke, children, join = true }: Props) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={stroke}
      strokeLinecap="round" strokeLinejoin={join ? 'round' : undefined} aria-hidden="true">
      {children}
    </svg>
  );
}

export function Logo() {
  return (
    <svg className="logo" width="30" height="30" viewBox="0 0 30 30" role="img" aria-label="Sync">
      <rect className="logo-a" x="2" y="8" width="18" height="5" rx="2.5"></rect>
      <rect className="logo-b" x="10" y="17" width="18" height="5" rx="2.5"></rect>
    </svg>
  );
}

/** Reports' two export buttons. */
export const ExportIcon = () => <Stroke size={16} stroke="2.2"><path d="M12 4v11M7 10l5 5 5-5M5 20h14" /></Stroke>;
/** Reports: this month from the one before. */
export const ArrowIcon = () => <Stroke size={20} stroke="2.2"><path d="M5 12h14M13 6l6 6-6 6" /></Stroke>;
/** Not in the mockup: back from an account's T (F3.6). */
export const BackIcon = () => <Stroke size={16} stroke="1.8"><path d="M15 6l-6 6 6 6" /></Stroke>;
/** Not in the mockup: the months after the Journal's (F3.23), a new draft and what is taken off one (F3.7). */
export const ForwardIcon = () => <Stroke size={16} stroke="1.8"><path d="M9 6l6 6-6 6" /></Stroke>;
export const PlusIcon = () => <Stroke size={16} stroke="1.8"><path d="M12 5v14M5 12h14" /></Stroke>;
export const CrossIcon = () => <Stroke size={16} stroke="1.8"><path d="M7 7l10 10M17 7L7 17" /></Stroke>;
export const HomeIcon = () => <Stroke size={22} stroke="1.8"><path d="M4 11l8-7 8 7v9h-5v-6H9v6H4z" /></Stroke>;
export const InboxIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M4 13l2.5-8h11L20 13v6H4z" /><path d="M4 13h5l1 2h4l1-2h5" /></Stroke>
);
export const JournalIcon = () => <Stroke size={22} stroke="1.8"><path d="M12 4v16M4 8h16" /></Stroke>;
export const InvoicesIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M6 3h9l4 4v14H6z" /><path d="M9 12h7M9 16h5" /></Stroke>
);
export const BankIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M3 10l9-6 9 6" /><path d="M5 10v8M10 10v8M14 10v8M19 10v8M3 21h18" /></Stroke>
);
export const ReportsIcon = () => <Stroke size={22} stroke="1.8"><path d="M5 20V10M12 20V4M19 20v-7" /></Stroke>;
export const CloseIcon = () => (
  <Stroke size={22} stroke="1.8"><rect x="5" y="11" width="14" height="10" rx="2" /><path d="M8 11V7a4 4 0 018 0v4" /></Stroke>
);
// P9.4, P7.12: new icons on the mockup's grid (24×24, stroke 1.8, round caps and joins), for the auditor and sysadmin rails.
export const TvaIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M19 5 5 19" /><circle cx="7.5" cy="7.5" r="2.5" /><circle cx="16.5" cy="16.5" r="2.5" /></Stroke>
);
export const AuditIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M4 6h10M4 11h6M4 16h5" /><circle cx="15.5" cy="14.5" r="3.5" /><path d="m18 17 2.5 2.5" /></Stroke>
);
export const IntegrityIcon = () => (
  <Stroke size={22} stroke="1.8">
    <path d="M10 14a4 4 0 005.7 0l3-3A4 4 0 0013 5.3l-1 1" /><path d="M14 10a4 4 0 00-5.7 0l-3 3a4 4 0 005.7 5.7l1-1" />
  </Stroke>
);
export const UsersIcon = () => (
  <Stroke size={22} stroke="1.8">
    <circle cx="9" cy="8" r="3.5" /><path d="M3 20a6 6 0 0112 0" /><path d="M16 4.6a3.5 3.5 0 010 6.8M18 14.4a6 6 0 013 5.6" />
  </Stroke>
);
export const SecurityIcon = () => (
  <Stroke size={22} stroke="1.8"><path d="M12 3l7 3v5c0 4.5-3 8-7 10-4-2-7-5.5-7-10V6z" /><path d="M9 12l2 2 4-4" /></Stroke>
);
export const LogsIcon = () => (
  <Stroke size={22} stroke="1.8"><rect x="4" y="5" width="16" height="14" rx="2" /><path d="M8 10l2 2-2 2M12 14h4" /></Stroke>
);
export const CalendarIcon = () => (
  <Stroke size={16} stroke="2"><rect x="4" y="5" width="16" height="15" rx="2" /><path d="M4 10h16M9 3v4M15 3v4" /></Stroke>
);
export const ChevronIcon = () => <Stroke size={14} stroke="2.4"><path d="M6 9l6 6 6-6" /></Stroke>;
export const SearchIcon = () => (
  <Stroke size={16} stroke="2.2" join={false}><circle cx="11" cy="11" r="6" /><path d="M20 20l-4.5-4.5" /></Stroke>
);

type Sized = { size: number; hidden?: boolean };

function Task({ size, hidden = false, d }: Sized & { d: string }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.9"
      strokeLinecap="round" strokeLinejoin="round" aria-hidden={hidden ? 'true' : undefined}>
      <path d={d} />
    </svg>
  );
}

export const DraftsStroke = (p: Sized) => <Task {...p} d="M9 13V9a3 3 0 116 0v4M5 13h14v4H5zM7 21h10" />;
export const BankStroke = (p: Sized) => <Task {...p} d="M3 10l9-6 9 6M5 10v8M10 10v8M14 10v8M19 10v8M3 21h18" />;
export const InboxStroke = (p: Sized) => <Task {...p} d="M4 13l2.5-8h11L20 13v6H4zM4 13h5l1 2h4l1-2h5" />;
export const LateStroke = (p: Sized) => <Task {...p} d="M7 3h10M7 21h10M8 3v3l4 6-4 6v3M16 3v3l-4 6 4 6v3" />;

export const LockSmall = () => (
  <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round"
    strokeLinejoin="round">
    <rect x="5" y="11" width="14" height="10" rx="2" /><path d="M8 11V7a4 4 0 017.5-2" />
  </svg>
);

export const ClockIcon = () => (
  <Stroke size={18} stroke="2"><path d="M3 12a9 9 0 109-9" /><path d="M3 4v5h5M12 7v5l3 2" /></Stroke>
);

// The Journal's (and the other screens') marks, from the mockup.
export const StampIcon = () => (
  <Stroke size={18} stroke="2"><path d="M9 13V9a3 3 0 116 0v4" /><path d="M5 13h14v4H5zM7 21h10" /></Stroke>
);
export const EqualsIcon = ({ size, stroke }: { size: number; stroke: string }) => (
  <Stroke size={size} stroke={stroke} join={false}><path d="M6 9.5h12M6 14.5h12" /></Stroke>
);
export const ClipIcon = () => (
  <svg className="clip" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2"
    strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <path d="M20 11l-8.5 8.5a5 5 0 01-7-7L13 4a3.5 3.5 0 015 5l-8.5 8.5a2 2 0 01-3-3L14 7" />
  </svg>
);
export const ReverseIcon = () => (
  <Stroke size={16} stroke="2"><path d="M9 14L4 9l5-5" /><path d="M4 9h11a5 5 0 010 10h-3" /></Stroke>
);

// The Inbox's (F2.26): from the mockup, then those it lacks (looking closer, a file to keep, taking one back).
export const NotEqualsIcon = ({ size }: { size: number }) => <Stroke size={size} stroke="2.4" join={false}><path d="M6 9.5h12M6 14.5h12M15.5 5l-7 14" /></Stroke>;
/** Invoices' small mark: the mockup draws its slash as a path of its own. */
export const UnequalIcon = () => <Stroke size={12} stroke="3" join={false}><path d="M6 9.5h12M6 14.5h12" /><path d="M15.5 5l-7 14" /></Stroke>;
export const LikeIcon = () => <Stroke size={16} stroke="2.2"><path d="M4 12a8 8 0 0114-5.3L20 9M20 4v5h-5M20 12a8 8 0 01-14 5.3L4 15M4 20v-5h5" /></Stroke>;
export const MeetIcon = () => <Stroke size={18} stroke="2"><path d="M2 12h6M5 9l3 3-3 3M22 12h-6M19 9l-3 3 3 3M12 5v14" /></Stroke>;
export const CloserIcon = () => <Stroke size={18} stroke="1.8"><circle cx="11" cy="11" r="6" /><path d="M20 20l-4.5-4.5M11 8.5v5M8.5 11h5" /></Stroke>;
export const WholeIcon = () => <Stroke size={18} stroke="1.8"><circle cx="11" cy="11" r="6" /><path d="M20 20l-4.5-4.5M8.5 11h5" /></Stroke>;
export const DownloadIcon = () => <Stroke size={18} stroke="1.8"><path d="M12 4v11M7 11l5 5 5-5M5 20h14" /></Stroke>;
export const NoPaperIcon = () => <Stroke size={40} stroke="1.6"><path d="M7 7l10 10M17 7L7 17" /></Stroke>;
export const TrayIcon = () => <Stroke size={56} stroke="1.5"><path d="M4 13l2.5-8h11L20 13v6H4z" /><path d="M4 13h5l1 2h4l1-2h5" /></Stroke>;
export const BankHead = () => <Stroke size={20} stroke="1.8"><path d="M3 10l9-6 9 6" /><path d="M5 10v8M10 10v8M14 10v8M19 10v8M3 21h18" /></Stroke>;
export const BooksHead = () => <Stroke size={20} stroke="1.8"><path d="M12 4v16M4 8h16" /></Stroke>;
export const HourglassIcon = () => <Stroke size={20} stroke="2"><path d="M7 3h10M7 21h10M8 3v3l4 6-4 6v3M16 3v3l-4 6 4 6v3" /></Stroke>;
export const LockIcon = ({ size, stroke }: { size: number; stroke: string }) => <Stroke size={size} stroke={stroke}><rect x="5" y="11" width="14" height="10" rx="2" /><path d="M8 11V7a4 4 0 018 0v4" /></Stroke>;
export const OpenLockIcon = () => <Stroke size={40} stroke="2"><rect x="5" y="11" width="14" height="10" rx="2" /><path d="M8 11V7a4 4 0 017.5-2" /></Stroke>;
export const SmallEquals = () => <Stroke size={10} stroke="2.8" join={false}><path d="M6 9.5h12M6 14.5h12" /></Stroke>;
export const SmallUnequal = () => <Stroke size={10} stroke="2.8" join={false}><path d="M6 9.5h12M6 14.5h12" /><path d="M15.5 5l-7 14" /></Stroke>;
