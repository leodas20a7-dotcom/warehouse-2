import clsx from 'clsx'
import { Inbox } from 'lucide-react'
import type { ReactNode } from 'react'

type Tone = 'gray' | 'green' | 'red' | 'amber' | 'blue' | 'cyan' | 'violet' | 'pink'
const tones: Record<Tone, string> = {
  gray: 'bg-[#F7F8FA] text-[#78879A] ring-[#E5E7EB]',
  green: 'bg-emerald-50 text-emerald-700 ring-emerald-600/20',
  red: 'bg-red-50 text-red-700 ring-red-600/20',
  amber: 'bg-amber-50 text-amber-800 ring-amber-600/20',
  blue: 'bg-blue-50 text-blue-700 ring-blue-600/20',
  cyan: 'bg-cyan-50 text-cyan-800 ring-cyan-600/20',
  violet: 'bg-violet-50 text-violet-700 ring-violet-600/20',
  pink: 'bg-[#FFF0F4] text-[#FF315F] ring-[#FF315F]/20',
}

export function Badge({ tone = 'gray', children }: { tone?: Tone; children: ReactNode }) {
  return (
    <span className={clsx('inline-flex items-center whitespace-nowrap rounded-full px-2.5 py-0.5 text-xs font-semibold ring-1 ring-inset ring-transparent', tones[tone])}>
      {children}
    </span>
  )
}

export function PageHeader({ title, actions, subtitle }: { title: string; subtitle?: ReactNode; actions?: ReactNode }) {
  return (
    <div className="mb-6 flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
      <div>
        <h1 className="text-2xl font-extrabold leading-tight tracking-tight text-[#17191F] sm:text-3xl">{title}</h1>
        {subtitle && <div className="mt-1.5 text-sm font-medium text-[#78879A]">{subtitle}</div>}
      </div>
      {actions && <div className="flex flex-wrap gap-2.5">{actions}</div>}
    </div>
  )
}

export function Card({ className, children }: { className?: string; children: ReactNode }) {
  return <div className={clsx('rounded-[20px] border border-[#E5E7EB] bg-white shadow-[var(--shadow-card)]', className)}>{children}</div>
}

export function EmptyState({ message, action }: { message: string; action?: ReactNode }) {
  return (
    <div className="flex flex-col items-center justify-center gap-3 px-4 py-12 text-center text-[#78879A]">
      <Inbox className="h-10 w-10 text-[#78879A]/40" aria-hidden />
      <p className="text-sm font-medium">{message}</p>
      {action}
    </div>
  )
}

export function ErrorState({ message, onRetry, retryLabel }: { message: string; onRetry?: () => void; retryLabel?: string }) {
  return (
    <div className="rounded-[20px] border border-red-200 bg-red-50 p-4 text-sm text-red-700" role="alert">
      {message}
      {onRetry && (
        <button className="ml-3 font-semibold underline" onClick={onRetry}>
          {retryLabel ?? 'Retry'}
        </button>
      )}
    </div>
  )
}

export function Toolbar({ children }: { children: ReactNode }) {
  return <div className="flex flex-col gap-2.5 border-b border-[#E5E7EB] p-4 sm:flex-row sm:flex-wrap sm:items-center">{children}</div>
}
