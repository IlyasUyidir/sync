import type { ReactNode } from 'react';
import { useRouteError } from 'react-router';
import { useOutcome } from './api/action';
import { ApiError } from './api/client';
import { monthYear } from './format';
import { Header } from './header/Header';
import { SCREENS, type Screen } from './routes';
import type { Session } from './session/session';
import { useSession } from './Shell';
import { sayDb, tr, useLang } from './lang';

// P7.12: pages the mockup does not have, from the tokens and components only (to approve).

/** F1.13: the database's sentence, its code in small text. */
export function Refusal({ sentence, code }: { sentence: string; code: string }) {
  return <p className="refusal" role="alert">{sayDb(sentence)}{code ? <small>{code}</small> : null}</p>;
}

function Titled({ session, title, children }: { session: Session; title: string; children?: ReactNode }) {
  return (
    <>
      <Header title={title} headline="" period={session.role === 'sysadmin' ? undefined : monthYear(session.today)} />
      {children}
    </>
  );
}

/** F1.10: another role's page. */
export function NotAllowed({ session, screen }: { session: Session; screen: Screen }) {
  return (
    <Titled session={session} title={tr(SCREENS[screen].label)}>
      <Refusal sentence={tr('Not allowed for your role')} code="" />
    </Titled>
  );
}

/** A screen of the role whose slice is not built yet: its title only. */
export function Unbuilt({ screen }: { screen: Screen }) {
  return <Titled session={useSession()} title={tr(SCREENS[screen].label)} />;
}

/** F1.13: a refusal of the database shows as it is; anything else asks for a reload. A refused action whose screen could
 * not read the books again stays in view above it. */
export function Failed() {
  useLang();
  const e = useRouteError();
  const { refused } = useOutcome();
  return (
    <>
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
      {e instanceof ApiError ? <Refusal sentence={e.message} code={e.code} /> : <p className="failed">{tr('Something went wrong. Reload the page.')}</p>}
    </>
  );
}
