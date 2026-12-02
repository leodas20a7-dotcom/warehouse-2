import clsx from 'clsx'

/** The WareOS mark: three clean storage slots, the middle one highlighted in neon pink. */
export function LogoMark({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 512 512" className={className} role="img" aria-label="WareOS">
      <rect width="512" height="512" rx="128" fill="#FFFFFF" stroke="#E5E7EB" strokeWidth="16" />
      <rect x="156" y="132" width="228" height="64" rx="32" fill="#17191F" />
      <rect x="128" y="224" width="256" height="64" rx="32" fill="#F1F3F6" />
      <rect x="252" y="232" width="124" height="48" rx="24" fill="#FF315F" />
      <rect x="128" y="316" width="228" height="64" rx="32" fill="#17191F" />
    </svg>
  )
}

/** Mark plus the name, for headers and the sign-in card. */
export function Logo({ className }: { className?: string; light?: boolean }) {
  return (
    <span className={clsx('inline-flex items-center gap-2.5', className)}>
      <LogoMark className="h-9 w-9 shrink-0 rounded-xl shadow-[var(--shadow-card)]" />
      <span className="font-display text-2xl font-extrabold leading-none tracking-tight text-[#17191F]">WareOS</span>
    </span>
  )
}
