import type { AppRole } from '../lib/types'

export type Area =
  | 'dashboard'
  | 'portal'
  | 'warehouses'
  | 'zones'
  | 'slots'
  | 'clients'
  | 'gate'
  | 'receipts'
  | 'stock'
  | 'dispatch'
  | 'challans'
  | 'users'
  | 'rates'
  | 'invoices'
  | 'ledger'
  | 'billingSettings'
  | 'advice'
  | 'notices'

const A: AppRole = 'SUPER_ADMIN'
const C: AppRole = 'CLIENT'
const X: AppRole = 'ACCOUNTANT'

/** Which roles can open each area (UI guard; the database enforces the same with RLS). */
export const AREA_ACCESS: Record<Area, readonly AppRole[]> = {
  dashboard: [A],
  portal: [C],
  warehouses: [A, X],
  zones: [A],
  slots: [A],
  clients: [A, X],
  gate: [A],
  receipts: [A, C],
  stock: [A, C],
  dispatch: [A, C],
  challans: [A, C],
  users: [A],
  rates: [A, X],
  invoices: [A, X, C],
  ledger: [A, X, C],
  billingSettings: [A, X],
  advice: [A, C],
  notices: [C],
}

/** Which roles can create / edit in each area. */
export const AREA_WRITE: Record<Area, readonly AppRole[]> = {
  dashboard: [],
  portal: [],
  warehouses: [A],
  zones: [A],
  slots: [A],
  clients: [A],
  gate: [A],
  receipts: [],             // created only by confirming a gate entry
  stock: [A],               // transfers and adjustments
  dispatch: [A, C],         // requests, picking, and challan confirmation
  challans: [],
  users: [A],
  rates: [A],               // accountants read and export only
  invoices: [A],
  ledger: [],
  billingSettings: [A],
  advice: [A, C],
  notices: [C],
}

export function canAccess(role: AppRole | null | undefined, area: Area): boolean {
  return !!role && AREA_ACCESS[area].includes(role)
}

export function canWrite(role: AppRole | null | undefined, area: Area): boolean {
  return !!role && AREA_WRITE[area].includes(role)
}

/** Approve / reject / cancel documents and adjust stock: administrators only. */
export function canDecide(role: AppRole | null | undefined): boolean {
  return role === 'SUPER_ADMIN'
}

/** Pick, receive, dispatch: administrators. */
export function canOperate(role: AppRole | null | undefined): boolean {
  return role === 'SUPER_ADMIN'
}

/** Roles a given user may create through the create-user Edge Function. */
export function creatableRoles(role: AppRole | null | undefined): AppRole[] {
  if (role === 'SUPER_ADMIN') return ['ACCOUNTANT']
  return []
}

export const NAV_ITEMS: { area: Area; path: string; labelKey: string }[] = [
  { area: 'dashboard', path: '/', labelKey: 'nav.dashboard' },
  { area: 'portal', path: '/', labelKey: 'nav.home' },
  { area: 'warehouses', path: '/warehouses', labelKey: 'nav.warehouses' },
  { area: 'zones', path: '/zones', labelKey: 'nav.zones' },
  { area: 'slots', path: '/slots', labelKey: 'nav.slots' },
  { area: 'clients', path: '/clients', labelKey: 'nav.clients' },
  { area: 'gate', path: '/gate', labelKey: 'nav.gate' },
  { area: 'receipts', path: '/receipts', labelKey: 'nav.receipts' },
  { area: 'stock', path: '/stock', labelKey: 'nav.stock' },
  { area: 'dispatch', path: '/dispatch', labelKey: 'nav.dispatch' },
  { area: 'challans', path: '/challans', labelKey: 'nav.challans' },
  { area: 'users', path: '/users', labelKey: 'nav.users' },
  { area: 'invoices', path: '/invoices', labelKey: 'nav.invoices' },
  { area: 'ledger', path: '/ledger', labelKey: 'nav.ledger' },
  { area: 'rates', path: '/rates', labelKey: 'nav.rates' },
  { area: 'billingSettings', path: '/billing-settings', labelKey: 'nav.billingSettings' },
  { area: 'advice', path: '/advice', labelKey: 'nav.advice' },
  { area: 'notices', path: '/notices', labelKey: 'nav.notices' },
]

export function navFor(role: AppRole | null | undefined) {
  return NAV_ITEMS.filter((i) => canAccess(role, i.area))
}
