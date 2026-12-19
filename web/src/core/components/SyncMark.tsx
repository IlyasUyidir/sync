// The mockup's sync mark: = in sync, ≠ out of sync (the slash).
export function SyncMark({ size, stroke, out }: { size: number; stroke: string; out: boolean }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={stroke}
      strokeLinecap="round" aria-hidden="true">
      <path d="M6 9.5h12M6 14.5h12" />
      {out ? <path d="M15.5 5l-7 14" /> : null}
    </svg>
  );
}
