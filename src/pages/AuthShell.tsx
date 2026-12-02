import type { ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { InstallApp } from '../components/InstallApp'
import { LanguageSwitch } from '../components/layout/LanguageSwitch'
import { Logo } from '../components/Logo'

export function AuthShell({ title, children }: { title: string; children: ReactNode }) {
  const { t } = useTranslation()
  return (
    <div className="relative flex min-h-full flex-col items-center justify-center bg-[#F7F8FA] p-4 sm:p-6">
      <div
        className="pointer-events-none fixed inset-0 bg-[radial-gradient(circle_at_50%_0%,rgba(255,49,95,0.07),transparent_55%)]"
        aria-hidden
      />
      <div className="absolute right-4 top-4 z-10 sm:right-6 sm:top-6">
        <div className="rounded-full border border-[#E5E7EB] bg-white px-3.5 py-1.5 shadow-[var(--shadow-card)]">
          <LanguageSwitch />
        </div>
      </div>
      <div className="relative w-full max-w-md rounded-[20px] border border-[#E5E7EB] bg-white p-7 shadow-[var(--shadow-float)] sm:p-9">
        <div className="mb-6 flex items-start justify-between gap-3">
          <div>
            <Logo />
            <p className="mt-2.5 text-xs font-medium text-[#78879A]">{t('app.tagline')}</p>
          </div>
          <span className="inline-flex items-center rounded-full bg-[#FFF0F4] px-2.5 py-1 text-[11px] font-semibold text-[#FF315F]">
            Warehouse OS
          </span>
        </div>
        <h1 className="mb-5 text-2xl font-extrabold tracking-tight text-[#17191F]">{title}</h1>
        {children}
      </div>
      <div className="relative mt-5 flex flex-wrap items-center justify-center gap-3 empty:hidden">
        <InstallApp className="rounded-full border border-[#E5E7EB] bg-white shadow-[var(--shadow-card)]" />
      </div>
    </div>
  )
}
