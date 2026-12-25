import type { ReactNode } from 'react';
import { Pop as Over } from '../../core/page/Pop';

/** A small card over the climb. */
export function Pop({ place, ...rest }: { label: string; place: 'ask' | 'step' | 'wide' | 'stage'; title: ReactNode; onClose: () => void; children: ReactNode }) {
  return <Over className={`tv-at-${place}`} {...rest} />;
}
