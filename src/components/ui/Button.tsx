import clsx from 'clsx'
import type { ButtonHTMLAttributes, ReactNode } from 'react'
import { Spinner } from './Spinner'

type Variant = 'primary' | 'secondary' | 'danger' | 'ghost'
const styles: Record<Variant, string> = {
  primary: 'bg-[#FF315F] text-white shadow-[var(--shadow-pink)] hover:bg-[#E6224F] hover:-translate-y-0.5 active:translate-y-0 disabled:bg-[#FF315F]/60 disabled:shadow-none',
  secondary: 'bg-white text-[#17191F] border border-[#E5E7EB] shadow-[var(--shadow-card)] hover:bg-[#F7F8FA] hover:border-[#D1D5DB] disabled:opacity-60',
  danger: 'bg-red-600 text-white shadow-sm hover:bg-red-700 disabled:bg-red-600/60',
  ghost: 'text-[#78879A] hover:bg-[#F7F8FA] hover:text-[#17191F] disabled:opacity-60',
}

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: Variant
  size?: 'sm' | 'md'
  loading?: boolean
  icon?: ReactNode
}

export function Button({
  variant = 'primary',
  size = 'md',
  loading,
  icon,
  className,
  children,
  disabled,
  type = 'button',
  ...rest
}: ButtonProps) {
  return (
    <button
      type={type}
      disabled={disabled || loading}
      className={clsx(
        'inline-flex items-center justify-center gap-2 rounded-full font-semibold transition-all duration-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#FF315F] disabled:cursor-not-allowed',
        size === 'sm' ? 'min-h-9 px-4 py-1.5 text-xs' : 'min-h-10 px-5 py-2 text-sm',
        styles[variant],
        className,
      )}
      {...rest}
    >
      {loading ? <Spinner className="h-4 w-4 text-current" /> : icon}
      {children}
    </button>
  )
}
