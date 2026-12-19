import { Header } from '../../core/header/Header';
import { monthName, monthYear } from '../../core/format';
import type { Session } from '../../core/session/session';

// F9: Home. The body (out-of-sync cards, Closing, TVA, Cash, Latest) waits for its data contract.
export function HomeScreen({ session }: { session: Session }) {
  return <Header title={monthName(session.today)} headline="" period={monthYear(session.today)} />;
}
