import clsx from 'clsx'
import {
  BookOpen, Bell, Boxes, Building2, ClipboardCheck, FileText, Grid3x3, KeyRound, LayoutDashboard,
  LogOut, Menu, PackageCheck, Package, Percent, Receipt, Settings, Truck, Users, Warehouse, X,
} from 'lucide-react'
import { useEffect, useState, type ComponentType } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, NavLink, Outlet, useLocation } from 'react-router-dom'
import { useAuth } from '../../auth/AuthProvider'
import { navFor, type Area } from '../../auth/roles'
import { LanguageSwitch } from './LanguageSwitch'
import { NotificationBell } from './NotificationBell'
import { SyncStatus } from './SyncStatus'
import { Logo } from '../Logo'
import { InstallApp } from '../InstallApp'
import { SupportWidget } from '../SupportWidget'

const ICONS: Record<Area, ComponentType<{ className?: string }>> = {
  dashboard: LayoutDashboard,
  warehouses: Warehouse,
  zones: Grid3x3,
  slots: Boxes,
  users: Users,
  portal: LayoutDashboard,
  clients: Building2,
  gate: Truck,
  receipts: ClipboardCheck,
  stock: Package,
  dispatch: PackageCheck,
  challans: FileText,
  rates: Percent,
  invoices: Receipt,
  ledger: BookOpen,
  billingSettings: Settings,
  advice: Truck,
  notices: Bell,
}

const GROUPS: { key: string; areas: Area[] }[] = [
  { key: 'main', areas: ['dashboard', 'portal'] },
  { key: 'operations', areas: ['advice', 'gate', 'receipts', 'stock', 'dispatch', 'challans'] },
  { key: 'clients', areas: ['clients', 'notices'] },
  { key: 'billing', areas: ['invoices', 'ledger', 'rates', 'billingSettings'] },
  { key: 'people', areas: ['users'] },
  { key: 'setup', areas: ['warehouses', 'zones', 'slots'] },
]

/** Quick primary shortcuts shown in the floating pill header and mobile bottom pill bar. */
const QUICK: Area[] = ['dashboard', 'portal', 'gate', 'stock', 'dispatch', 'invoices', 'advice']

export function AppLayout() {
  const { t, i18n } = useTranslation()
  const { profile, signOut } = useAuth()
  const [open, setOpen] = useState(false)
  const location = useLocation()
  const items = navFor(profile?.role)
  const quick = items.filter((i) => QUICK.includes(i.area)).slice(0, 4)
  const headerPills = items.filter((i) => QUICK.includes(i.area)).slice(0, 5)

  useEffect(() => setOpen(false), [location.pathname])

  // apply the language saved on the profile once, if the user never picked one on this device
  useEffect(() => {
    let stored: string | null = null
    try { stored = localStorage.getItem('wms.lang') } catch { /* private mode */ }
    if (!stored && profile?.preferred_language && profile.preferred_language !== i18n.resolvedLanguage) {
      void i18n.changeLanguage(profile.preferred_language)
    }
  }, [profile?.preferred_language, i18n])

  const nav = (
    <nav className="min-h-0 flex-1 overflow-y-auto px-3 pb-5" aria-label="Main">
      {GROUPS.map((g) => {
        const list = items.filter((i) => g.areas.includes(i.area))
        if (!list.length) return null
        return (
          <div key={g.key} className="mb-3">
            {g.key !== 'main' && (
              <div className="mx-3 mb-1.5 mt-4 border-t border-[#E5E7EB]/80 pt-3 text-[11px] font-semibold tracking-wider text-[#78879A] uppercase">
                {t(`nav.group.${g.key}`)}
              </div>
            )}
            <div className="space-y-1">
              {list.map((item) => {
                const Icon = ICONS[item.area]
                return (
                  <NavLink
                    key={item.path}
                    to={item.path}
                    end={item.path === '/'}
                    className={({ isActive }) =>
                      clsx(
                        'group flex items-center gap-3 rounded-full px-3.5 py-2 text-sm font-medium transition-all duration-200',
                        isActive
                          ? 'bg-[#FF315F] text-white shadow-[var(--shadow-pink)]'
                          : 'text-[#78879A] hover:bg-[#F7F8FA] hover:text-[#17191F]',
                      )
                    }
                  >
                    {({ isActive }) => (
                      <>
                        <Icon className={clsx('h-4 w-4 shrink-0 transition-colors', isActive ? 'text-white' : 'text-[#17191F]/70 group-hover:text-[#17191F]')} />
                        <span className="truncate">{t(item.labelKey)}</span>
                      </>
                    )}
                  </NavLink>
                )
              })}
            </div>
          </div>
        )
      })}
    </nav>
  )

  const brand = (
    <div className="px-5 py-5">
      <Logo />
    </div>
  )

  return (
    <div className="relative flex h-dvh overflow-hidden bg-[#F7F8FA]">
      {/* desktop light floating sidebar */}
      <aside className="hidden h-full w-64 shrink-0 flex-col p-3 pr-0 lg:flex">
        <div className="flex min-h-0 flex-1 flex-col rounded-[20px] border border-[#E5E7EB] bg-white shadow-[var(--shadow-card)]">
          {brand}
          {nav}
        </div>
      </aside>

      {/* mobile drawer */}
      {open && (
        <div className="fixed inset-0 z-40 lg:hidden">
          <div className="absolute inset-0 bg-[#17191F]/25 backdrop-blur-xs" onClick={() => setOpen(false)} />
          <aside className="relative flex h-full w-72 flex-col overflow-hidden border-r border-[#E5E7EB] bg-white shadow-[var(--shadow-float)]">
            <button
              className="absolute right-3 top-4 rounded-full p-1.5 text-[#78879A] hover:bg-[#F7F8FA] hover:text-[#17191F]"
              onClick={() => setOpen(false)}
              aria-label={t('common.close')}
            >
              <X className="h-5 w-5" />
            </button>
            {brand}
            {nav}
          </aside>
        </div>
      )}

      <div className="flex min-w-0 flex-1 flex-col">
        {/* floating pill-shaped top navigation */}
        <header className="sticky top-3 z-30 mx-3 mt-3 flex h-14 items-center gap-2.5 rounded-full border border-[#E5E7EB] bg-white/95 px-3.5 shadow-[var(--shadow-float)] backdrop-blur-md sm:mx-6 sm:px-5">
          <button
            className="rounded-full p-2 text-[#17191F] transition-colors hover:bg-[#F7F8FA] lg:hidden"
            onClick={() => setOpen(true)}
            aria-label={t('header.menu')}
          >
            <Menu className="h-5 w-5" />
          </button>

          {/* pill quick-nav on desktop */}
          <nav className="hidden items-center gap-1 xl:flex" aria-label="Quick">
            {headerPills.map((item) => (
              <NavLink
                key={item.path}
                to={item.path}
                end={item.path === '/'}
                className={({ isActive }) =>
                  clsx(
                    'rounded-full px-3.5 py-1.5 text-xs font-semibold transition-all duration-200',
                    isActive
                      ? 'bg-[#FF315F] text-white shadow-[var(--shadow-pink)]'
                      : 'text-[#78879A] hover:bg-[#F7F8FA] hover:text-[#17191F]',
                  )
                }
              >
                {t(item.labelKey)}
              </NavLink>
            ))}
          </nav>

          <div className="flex-1" />
          <SyncStatus />
          <InstallApp className="hidden rounded-full sm:inline-flex" />
          <NotificationBell />
          <LanguageSwitch userId={profile?.id} />
          <div className="hidden items-center gap-2.5 rounded-full border border-[#E5E7EB] bg-[#F7F8FA] py-1 pl-1.5 pr-3 sm:flex">
            <span
              className="flex h-7 w-7 items-center justify-center rounded-full bg-[#FFF0F4] text-xs font-bold text-[#FF315F]"
              aria-hidden
            >
              {(profile?.full_name || profile?.email || '?').slice(0, 1).toUpperCase()}
            </span>
            <div className="text-left leading-tight">
              <div className="text-xs font-semibold text-[#17191F]">{profile?.full_name || profile?.email}</div>
              <div className="text-[10px] font-medium text-[#78879A]">{profile ? t(`roles.${profile.role}`) : ''}</div>
            </div>
          </div>
          <Link
            to="/account/password"
            className="rounded-full p-2 text-[#78879A] transition-colors hover:bg-[#F7F8FA] hover:text-[#17191F]"
            title={t('header.changePassword')}
            aria-label={t('header.changePassword')}
          >
            <KeyRound className="h-4 w-4" />
          </Link>
          <button
            onClick={() => signOut()}
            className="rounded-full p-2 text-[#78879A] transition-colors hover:bg-[#FFF0F4] hover:text-[#FF315F]"
            title={t('header.logout')}
            aria-label={t('header.logout')}
          >
            <LogOut className="h-4 w-4" />
          </button>
        </header>

        <main className="flex-1 overflow-y-auto p-4 pb-28 sm:p-6 lg:p-8 lg:pb-10">
          <div className="mx-auto w-full max-w-7xl"><Outlet /></div>
        </main>

        {/* mobile floating pill bottom bar */}
        {quick.length > 0 && (
          <nav
            className="fixed inset-x-3 bottom-3 z-30 grid rounded-full border border-[#E5E7EB] bg-white/95 px-2 py-1 shadow-[var(--shadow-float)] backdrop-blur-md lg:hidden"
            style={{ gridTemplateColumns: `repeat(${quick.length}, minmax(0, 1fr))` }}
            aria-label={t('header.quick')}
          >
            {quick.map((item) => {
              const Icon = ICONS[item.area]
              return (
                <NavLink
                  key={item.path}
                  to={item.path}
                  end={item.path === '/'}
                  className={({ isActive }) =>
                    clsx(
                      'flex min-h-12 flex-col items-center justify-center gap-0.5 rounded-full text-[11px] font-semibold transition-colors',
                      isActive ? 'bg-[#FFF0F4] text-[#FF315F]' : 'text-[#78879A]',
                    )
                  }
                >
                  <Icon className="h-4 w-4" />
                  <span className="truncate">{t(item.labelKey)}</span>
                </NavLink>
              )
            })}
          </nav>
        )}
      </div>
      <SupportWidget />
    </div>
  )
}
