import { useQuery } from '@tanstack/react-query'
import { AlertTriangle, CalendarClock, ClipboardList, Package, ServerCrash, Users } from 'lucide-react'
import { useTranslation } from 'react-i18next'
import { Link } from 'react-router-dom'
import { Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts'
import { Card, ErrorState } from '../../components/ui/misc'
import { Spinner } from '../../components/ui/Spinner'
import { formatNumber } from '../../lib/format'
import { formatINR } from '../../lib/money'
import { supabase } from '../../lib/supabase'

interface AdminDash {
  occupancy: { warehouse: string; zone: string; zone_name: string; slots: number; occupied: number; reserved: number }[]
  revenue: { rent_paise: number; labour_paise: number; other_paise: number }
  outstanding_paise: number
  top_clients: { client_id: string; name: string; taxable_paise: number }[]
  expiring: { lines: number; days: number }
  open_alerts: { total: number; critical: number }
  sensors_offline: number
  maintenance_due: number
  cron_warnings: { job: string; status: string | null; last_ok_at: string | null; error: string | null }[]
  no_manager: string[]
  pending_change_requests: number
}

function Stat({ to, icon, label, value, sub, tone }: { to?: string; icon: React.ReactNode; label: string; value: string; sub?: string; tone?: 'red' | 'amber' }) {
  const body = (<><div className="flex items-center gap-2 text-xs font-semibold text-[#78879A]">{icon}{label}</div><div className="mt-1.5 text-2xl font-extrabold tracking-tight text-[#17191F]">{value}</div>{sub && <div className="mt-0.5 text-xs font-medium text-[#78879A]">{sub}</div>}</>)
  const cls = `block min-h-24 rounded-[20px] border p-5 shadow-[var(--shadow-card)] transition-all duration-200 ${tone === 'red' ? 'border-red-300 bg-red-50' : tone === 'amber' ? 'border-amber-300 bg-amber-50' : 'border-[#E5E7EB] bg-white'}`
  return to ? <Link to={to} className={`${cls} hover:-translate-y-0.5 hover:border-[#FF315F]/40 hover:shadow-[var(--shadow-float)]`}>{body}</Link> : <div className={cls}>{body}</div>
}

export function AdminDashboard() {
  const { t, i18n } = useTranslation()
  const lang = i18n.resolvedLanguage
  const q = useQuery({ queryKey: ['admin_dashboard'], refetchInterval: 180_000, queryFn: async () => { const { data, error } = await supabase.rpc('admin_dashboard'); if (error) throw error; return data as unknown as AdminDash } })
  if (q.isPending) return <div className="flex justify-center p-6"><Spinner /></div>
  if (q.error || !q.data) return <ErrorState message={t('common.error')} onRetry={() => q.refetch()} />
  const d = q.data
  const byWh = Object.values(d.occupancy.reduce<Record<string, { warehouse: string; slots: number; occupied: number }>>((a, z) => { const w = (a[z.warehouse] ??= { warehouse: z.warehouse, slots: 0, occupied: 0 }); w.slots += z.slots; w.occupied += z.occupied; return a }, {}))
  const total = d.revenue.rent_paise + d.revenue.labour_paise + d.revenue.other_paise
  return (
    <section className="mb-8 space-y-4" aria-label={t('dash.adminTitle')} data-testid="admin-dashboard">
      {(d.cron_warnings.length > 0 || d.no_manager.length > 0) && (
        <div className="space-y-2" role="alert">
          {d.cron_warnings.map((w) => <div key={w.job} className="flex items-start gap-2 rounded-lg border border-red-300 bg-red-50 p-3 text-sm text-red-800"><ServerCrash className="mt-0.5 h-4 w-4 shrink-0" /><span><b>{w.job}</b>: {w.status === 'FAILED' ? t('dash.jobFailed', { error: w.error ?? '' }) : t('dash.jobStale')}</span></div>)}
          {d.no_manager.length > 0 && <div className="flex items-start gap-2 rounded-lg border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900"><Users className="mt-0.5 h-4 w-4 shrink-0" />{t('dash.noManager', { list: d.no_manager.join(', ') })} <Link to="/warehouses" className="font-medium underline">{t('dash.assign')}</Link></div>}
        </div>)}
      <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
        <Stat to="/billing-reports" icon={<Package className="h-4 w-4" />} label={t('dash.revenueMonth')} value={formatINR(total)} sub={`${t('dash.rent')} ${formatINR(d.revenue.rent_paise)} · ${t('dash.labour')} ${formatINR(d.revenue.labour_paise)}`} />
        <Stat to="/ledger" icon={<ClipboardList className="h-4 w-4" />} label={t('dash.outstanding')} value={formatINR(d.outstanding_paise)} />
        <Stat to="/stock" icon={<CalendarClock className="h-4 w-4" />} label={t('dash.expiring')} value={formatNumber(d.expiring.lines, lang)} sub={t('dash.withinDays', { days: d.expiring.days })} tone={d.expiring.lines > 0 ? 'amber' : undefined} />
        <Stat to="/alerts" icon={<AlertTriangle className="h-4 w-4" />} label={t('dash.openAlerts')} value={formatNumber(d.open_alerts.total, lang)} sub={d.open_alerts.critical ? t('dash.critical', { count: d.open_alerts.critical }) : undefined} tone={d.open_alerts.critical ? 'red' : undefined} />
      </div>
      <div className="grid gap-4 lg:grid-cols-2">
        <Card className="p-5"><h2 className="mb-3 text-base font-bold text-[#17191F]">{t('dash.occupancyByWarehouse')}</h2>
          <div className="h-56"><ResponsiveContainer width="100%" height="100%"><BarChart data={byWh}><CartesianGrid strokeDasharray="3 3" stroke="#E5E7EB" /><XAxis dataKey="warehouse" tick={{ fill: '#78879A', fontSize: 12 }} /><YAxis allowDecimals={false} tick={{ fill: '#78879A', fontSize: 12 }} /><Tooltip /><Bar dataKey="occupied" stackId="a" fill="#FF315F" radius={[6, 6, 0, 0]} name={t('dash.occupied')} /><Bar dataKey="slots" fill="#E5E7EB" radius={[6, 6, 0, 0]} name={t('dash.slots')} /></BarChart></ResponsiveContainer></div></Card>
        <Card className="p-5"><h2 className="mb-3 text-base font-bold text-[#17191F]">{t('dash.occupancyByZone')}</h2>
          <ul className="max-h-56 divide-y divide-[#E5E7EB]/70 overflow-y-auto text-sm">{d.occupancy.map((z) => <li key={z.warehouse + z.zone} className="flex justify-between gap-2 py-2"><span className="font-medium text-[#17191F]">{z.warehouse} · {z.zone} {z.zone_name}</span><span className="text-[#78879A]">{z.occupied}/{z.slots} ({z.slots ? Math.round((z.occupied * 100) / z.slots) : 0}%)</span></li>)}</ul></Card>
        <Card className="p-5"><h2 className="mb-3 text-base font-bold text-[#17191F]">{t('dash.topClients')}</h2>
          <ul className="divide-y divide-[#E5E7EB]/70 text-sm">{d.top_clients.map((c) => <li key={c.client_id} className="flex justify-between gap-2 py-2"><span className="font-medium text-[#17191F]">{c.name}</span><span className="font-bold text-[#17191F]">{formatINR(c.taxable_paise)}</span></li>)}{!d.top_clients.length && <li className="py-2 text-[#78879A]">{t('dash.noInvoices')}</li>}</ul></Card>
        <Card className="p-5"><h2 className="mb-3 text-base font-bold text-[#17191F]">{t('dash.revenueSplit')}</h2>
          <div className="space-y-3 text-sm">{([['rent', d.revenue.rent_paise], ['labour', d.revenue.labour_paise], ['other', d.revenue.other_paise]] as const).map(([k, v]) => (
            <div key={k}><div className="mb-1 flex justify-between"><span className="font-medium text-[#17191F]">{t(`dash.${k}`)}</span><span className="font-semibold text-[#17191F]">{formatINR(v)}</span></div><div className="h-2.5 overflow-hidden rounded-full bg-[#F7F8FA]"><div className="h-2.5 rounded-full bg-[#FF315F]" style={{ width: `${total ? Math.round((v * 100) / total) : 0}%` }} /></div></div>))}</div></Card>
      </div>
    </section>
  )
}
