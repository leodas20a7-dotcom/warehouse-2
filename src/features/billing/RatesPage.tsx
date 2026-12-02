import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { Lock, Pencil, Plus, Replace } from 'lucide-react'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { toast } from 'sonner'
import { useAuth } from '../../auth/AuthProvider'
import { canWrite } from '../../auth/roles'
import { Button } from '../../components/ui/Button'
import { Field, Input, Select } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { Badge, Card, PageHeader } from '../../components/ui/misc'
import { Spinner } from '../../components/ui/Spinner'
import { errorMessage } from '../../lib/errors'
import { formatDate } from '../../lib/format'
import { formatINR, rupeesToPaise } from '../../lib/money'
import { supabase } from '../../lib/supabase'
import type { LabourRate, RateCard, RentRate } from '../../lib/types'
import { useBrigadeTypes, useClients, useWarehouses } from '../shared/queries'
import { LABOUR_ACTIVITIES, LABOUR_BASES, STORAGE_TYPES } from './common'
import { useClientGroups } from './queries'

const todayIso = () => new Date(Date.now() + 5.5 * 3600_000).toISOString().slice(0, 10)
const dayBefore = (iso: string) => new Date(Date.parse(`${iso}T00:00:00Z`) - 86_400_000).toISOString().slice(0, 10)
const rup = (v: string) => { try { return rupeesToPaise(v) } catch { return null } }
const num = (v: string) => (v.trim() === '' ? null : Number(v))
const invalidate = (qc: ReturnType<typeof useQueryClient>) => { for (const k of ['rate_cards', 'rent_rates', 'labour_rates']) void qc.invalidateQueries({ queryKey: [k] }) }

// ---------------------------------------------------------------- rate cards ----------------------------------------------------------------
function CardForm({ onClose }: { onClose: () => void }) {
  const { t } = useTranslation()
  const qc = useQueryClient()
  const clients = useClients(); const groups = useClientGroups(); const warehouses = useWarehouses()
  const [f, setF] = useState({ name: '', scope: 'CLIENT' as RateCard['scope'], client_id: '', group_id: '', warehouse_id: '', valid_from: todayIso(), valid_to: '', storage: 'FROZEN' as RentRate['storage_type'], rentRate: '' })
  const set = (k: keyof typeof f, v: string) => setF({ ...f, [k]: v })
  const rentPaise = f.rentRate.trim() ? rup(f.rentRate) : 0
  const keyOk = f.scope === 'GLOBAL' || (f.scope === 'CLIENT' && f.client_id) || (f.scope === 'GROUP' && f.group_id) || (f.scope === 'WAREHOUSE' && f.warehouse_id)
  const save = useMutation({
    mutationFn: async () => {
      const { data: card, error } = await supabase.from('rate_cards').insert({
        name: f.name.trim(), scope: f.scope, client_id: f.scope === 'CLIENT' ? f.client_id : null, group_id: f.scope === 'GROUP' ? f.group_id : null, warehouse_id: f.scope === 'WAREHOUSE' ? f.warehouse_id : null,
        valid_from: f.valid_from, valid_to: f.valid_to || null, rent_discount_bp: 0, labour_discount_bp: 0, free_days: 0, min_billing_days: 0,
      }).select('id').single()
      if (error) throw error
      if (rentPaise && rentPaise > 0) {
        const { error: rErr } = await supabase.from('rent_rates').insert({
          rate_card_id: card.id, storage_type: f.storage, temp_min: null, temp_max: null, brigade_type_id: null, basis: 'PER_BRIGADE', rate_paise: rentPaise, tier_from: null, tier_to: null, valid_from: f.valid_from,
        })
        if (rErr) throw rErr
      }
    },
    onSuccess: () => { toast.success(t('rates.cardCreated')); invalidate(qc); onClose() },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
  return (
    <Modal open title={t('rates.newCard')} onClose={onClose} footer={<><Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
      <Button loading={save.isPending} disabled={!f.name.trim() || !keyOk || !f.valid_from || rentPaise === null} onClick={() => save.mutate()}>{t('common.create')}</Button></>}>
      <div className="grid grid-cols-2 gap-3 text-sm">
        <Field label={t('common.name')} htmlFor="rc-name" className="col-span-2"><Input id="rc-name" value={f.name} onChange={(e) => set('name', e.target.value)} /></Field>
        <Field label={t('rates.scope')} htmlFor="rc-scope" hint={t('rates.scopeHelp')}><Select id="rc-scope" value={f.scope} onChange={(e) => set('scope', e.target.value)}>{(['CLIENT', 'GROUP', 'WAREHOUSE', 'GLOBAL'] as const).map((s) => <option key={s} value={s}>{t(`rates.scope${s}`)}</option>)}</Select></Field>
        {f.scope === 'CLIENT' && <Field label={t('common.client')} htmlFor="rc-client"><Select id="rc-client" value={f.client_id} onChange={(e) => set('client_id', e.target.value)}><option value="">{t('common.select')}</option>{(clients.data ?? []).map((c) => <option key={c.id} value={c.id}>{c.company_name}</option>)}</Select></Field>}
        {f.scope === 'GROUP' && <Field label={t('rates.group')} htmlFor="rc-group"><Select id="rc-group" value={f.group_id} onChange={(e) => set('group_id', e.target.value)}><option value="">{t('common.select')}</option>{(groups.data ?? []).map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}</Select></Field>}
        {f.scope === 'WAREHOUSE' && <Field label={t('common.warehouse')} htmlFor="rc-wh"><Select id="rc-wh" value={f.warehouse_id} onChange={(e) => set('warehouse_id', e.target.value)}><option value="">{t('common.select')}</option>{(warehouses.data ?? []).map((w) => <option key={w.id} value={w.id}>{w.code} · {w.name}</option>)}</Select></Field>}
        <Field label={t('rates.validFrom')} htmlFor="rc-from"><Input id="rc-from" type="date" value={f.valid_from} onChange={(e) => set('valid_from', e.target.value)} /></Field>
        <Field label={t('rates.validTo')} htmlFor="rc-to" optional><Input id="rc-to" type="date" value={f.valid_to} onChange={(e) => set('valid_to', e.target.value)} /></Field>
        <Field label={t('billing.storageType')} htmlFor="rc-st"><Select id="rc-st" value={f.storage} onChange={(e) => set('storage', e.target.value)}>{STORAGE_TYPES.map((s) => <option key={s} value={s}>{t(`storageType.${s}`)}</option>)}</Select></Field>
        <Field label={`${t('rates.rateRupees')} (${t('rates.perBrigadeDay')})`} htmlFor="rc-rate" optional><Input id="rc-rate" inputMode="decimal" value={f.rentRate} onChange={(e) => set('rentRate', e.target.value)} /></Field>
      </div>
    </Modal>
  )
}

function RentRateForm({ card, replacing, onClose }: { card: RateCard; replacing: RentRate | null; onClose: () => void }) {
  const { t } = useTranslation()
  const qc = useQueryClient()
  const types = useBrigadeTypes()
  const r = replacing
  const [f, setF] = useState({ storage: (r?.storage_type ?? 'FROZEN') as RentRate['storage_type'], tmin: r?.temp_min?.toString() ?? '', tmax: r?.temp_max?.toString() ?? '', bt: r?.brigade_type_id ?? '', basis: (r?.basis ?? 'PER_BRIGADE') as RentRate['basis'],
    rate: r ? (r.rate_paise / 100).toFixed(2) : '', from: todayIso() > card.valid_from ? todayIso() : card.valid_from })
  const set = (k: keyof typeof f, v: string) => setF({ ...f, [k]: v })
  const paise = rup(f.rate)
  const bandOk = (f.tmin === '') === (f.tmax === '')
  const save = useMutation({
    mutationFn: async () => {
      if (r) { const { error } = await supabase.from('rent_rates').update({ valid_to: dayBefore(f.from) }).eq('id', r.id); if (error) throw error }
      const { error } = await supabase.from('rent_rates').insert({ rate_card_id: card.id, storage_type: f.storage, temp_min: num(f.tmin), temp_max: num(f.tmax), brigade_type_id: f.bt || null, basis: f.basis, rate_paise: paise!, tier_from: null, tier_to: null, valid_from: f.from })
      if (error) throw error
    },
    onSuccess: () => { toast.success(t('rates.rateSaved')); invalidate(qc); onClose() },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
  return (
    <Modal open title={r ? t('rates.newVersion') : t('rates.addRentRate')} onClose={onClose} footer={<><Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
      <Button loading={save.isPending} disabled={paise === null || !bandOk || (r !== null && f.from <= r.valid_from)} onClick={() => save.mutate()}>{t('common.save')}</Button></>}>
      <div className="grid grid-cols-2 gap-3 text-sm">
        {r && <p className="col-span-2 rounded-lg bg-slate-50 p-2 text-slate-600">{t('rates.versionHelp', { date: formatDate(dayBefore(f.from)) })}</p>}
        <Field label={t('billing.storageType')} htmlFor="rr-st"><Select id="rr-st" value={f.storage} onChange={(e) => set('storage', e.target.value)}>{STORAGE_TYPES.map((s) => <option key={s} value={s}>{t(`storageType.${s}`)}</option>)}</Select></Field>
        <Field label={t('rates.basis')} htmlFor="rr-basis"><Select id="rr-basis" value={f.basis} onChange={(e) => set('basis', e.target.value)}><option value="PER_BRIGADE">{t('rates.perBrigadeDay')}</option><option value="PER_M3">{t('rates.perM3Day')}</option></Select></Field>
        <Field label={t('rates.tempMin')} htmlFor="rr-tmin" optional><Input id="rr-tmin" inputMode="decimal" value={f.tmin} onChange={(e) => set('tmin', e.target.value)} /></Field>
        <Field label={t('rates.tempMax')} htmlFor="rr-tmax" optional><Input id="rr-tmax" inputMode="decimal" value={f.tmax} onChange={(e) => set('tmax', e.target.value)} /></Field>
        <Field label={t('rates.brigadeType')} htmlFor="rr-bt" optional><Select id="rr-bt" value={f.bt} onChange={(e) => set('bt', e.target.value)}><option value="">{t('rates.anyBrigadeType')}</option>{(types.data ?? []).map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</Select></Field>
        <Field label={t('rates.rateRupees')} htmlFor="rr-rate"><Input id="rr-rate" inputMode="decimal" value={f.rate} onChange={(e) => set('rate', e.target.value)} /></Field>
        <Field label={t('rates.validFrom')} htmlFor="rr-from" className="col-span-2"><Input id="rr-from" type="date" value={f.from} onChange={(e) => set('from', e.target.value)} /></Field>
      </div>
    </Modal>
  )
}

function LabourRateForm({ card, replacing, onClose }: { card: RateCard; replacing: LabourRate | null; onClose: () => void }) {
  const { t } = useTranslation()
  const qc = useQueryClient()
  const r = replacing
  const [f, setF] = useState({ activity: (r?.activity ?? 'UNLOADING') as LabourRate['activity'], basis: (r?.basis ?? 'PER_PACKAGE') as LabourRate['basis'], rate: r ? (r.rate_paise / 100).toFixed(2) : '',
    from: todayIso() > card.valid_from ? todayIso() : card.valid_from })
  const set = (k: keyof typeof f, v: string) => setF({ ...f, [k]: v })
  const paise = rup(f.rate)
  const save = useMutation({
    mutationFn: async () => {
      if (r) { const { error } = await supabase.from('labour_rates').update({ valid_to: dayBefore(f.from) }).eq('id', r.id); if (error) throw error }
      const { error } = await supabase.from('labour_rates').insert({ rate_card_id: card.id, activity: f.activity, basis: f.basis, rate_paise: paise!, cold_premium_type: 'NONE', cold_premium_value: 0, night_multiplier_bp: 10000, overtime_multiplier_bp: 10000, valid_from: f.from })
      if (error) throw error
    },
    onSuccess: () => { toast.success(t('rates.rateSaved')); invalidate(qc); onClose() },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
  return (
    <Modal open title={r ? t('rates.newVersion') : t('rates.addLabourRate')} onClose={onClose} footer={<><Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
      <Button loading={save.isPending} disabled={paise === null || (r !== null && f.from <= r.valid_from)} onClick={() => save.mutate()}>{t('common.save')}</Button></>}>
      <div className="grid grid-cols-2 gap-3 text-sm">
        {r && <p className="col-span-2 rounded-lg bg-slate-50 p-2 text-slate-600">{t('rates.versionHelp', { date: formatDate(dayBefore(f.from)) })}</p>}
        <Field label={t('rates.activity')} htmlFor="lr-act"><Select id="lr-act" value={f.activity} onChange={(e) => set('activity', e.target.value)}>{LABOUR_ACTIVITIES.map((a) => <option key={a} value={a}>{t(`labourActivity.${a}`)}</option>)}</Select></Field>
        <Field label={t('rates.basis')} htmlFor="lr-basis"><Select id="lr-basis" value={f.basis} onChange={(e) => set('basis', e.target.value)}>{LABOUR_BASES.map((b) => <option key={b} value={b}>{t(`labourBasis.${b}`)}</option>)}</Select></Field>
        <Field label={t('rates.rateRupees')} htmlFor="lr-rate"><Input id="lr-rate" inputMode="decimal" value={f.rate} onChange={(e) => set('rate', e.target.value)} /></Field>
        <Field label={t('rates.validFrom')} htmlFor="lr-from"><Input id="lr-from" type="date" value={f.from} onChange={(e) => set('from', e.target.value)} /></Field>
      </div>
    </Modal>
  )
}

function CardEditor({ card, editable, onClose }: { card: RateCard; editable: boolean; onClose: () => void }) {
  const { t } = useTranslation()
  const qc = useQueryClient()
  const rent = useQuery({ queryKey: ['rent_rates', card.id], queryFn: async () => { const { data, error } = await supabase.from('rent_rates').select('*').eq('rate_card_id', card.id).is('deleted_at', null).order('storage_type').order('valid_from', { ascending: false }); if (error) throw error; return data } })
  const labour = useQuery({ queryKey: ['labour_rates', card.id], queryFn: async () => { const { data, error } = await supabase.from('labour_rates').select('*').eq('rate_card_id', card.id).is('deleted_at', null).order('activity').order('valid_from', { ascending: false }); if (error) throw error; return data } })
  const used = useQuery({ queryKey: ['rates_used', card.id], queryFn: async () => {
    const ids = [...(rent.data ?? []), ...(labour.data ?? [])].map((x) => x.id)
    if (!ids.length) return new Set<string>()
    const { data, error } = await supabase.from('invoice_lines').select('rate_ids').overlaps('rate_ids', ids); if (error) throw error
    return new Set((data ?? []).flatMap((l) => l.rate_ids))
  }, enabled: !!rent.data && !!labour.data })
  const [rentForm, setRentForm] = useState<{ replacing: RentRate | null } | null>(null)
  const [labourForm, setLabourForm] = useState<{ replacing: LabourRate | null } | null>(null)
  const today = todayIso()
  const close = useMutation({
    mutationFn: async ({ table, id }: { table: 'rent_rates' | 'labour_rates'; id: string }) => { const { error } = await supabase.from(table).update({ valid_to: dayBefore(today) < card.valid_from ? card.valid_from : dayBefore(today) }).eq('id', id); if (error) throw error },
    onSuccess: () => { toast.success(t('rates.rateClosed')); invalidate(qc) },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
  const status = (r: { valid_from: string; valid_to: string | null }) => r.valid_to && r.valid_to < today ? <Badge>{t('rates.expired')}</Badge> : r.valid_from > today ? <Badge tone="blue">{t('rates.future')}</Badge> : <Badge tone="green">{t('rates.current')}</Badge>
  const usedBadge = (id: string) => used.data?.has(id) ? <span title={t('rates.usedHelp')}><Lock className="inline h-3.5 w-3.5 text-slate-400" aria-label={t('rates.used')} /></span> : null
  const actions = (table: 'rent_rates' | 'labour_rates', r: RentRate | LabourRate) => editable && (!r.valid_to || r.valid_to >= today) && (
    <span className="whitespace-nowrap">
      <Button size="sm" variant="ghost" icon={<Replace className="h-3.5 w-3.5" />} onClick={() => table === 'rent_rates' ? setRentForm({ replacing: r as RentRate }) : setLabourForm({ replacing: r as LabourRate })}>{t('rates.newVersion')}</Button>
      <Button size="sm" variant="ghost" onClick={() => close.mutate({ table, id: r.id })}>{t('rates.closeRate')}</Button>
    </span>)
  return (
    <Modal open size="lg" title={card.name} onClose={onClose}>
      <div className="space-y-5 text-sm">
        <p className="text-slate-600">{t(`rates.scope${card.scope}`)} · {formatDate(card.valid_from)} – {card.valid_to ? formatDate(card.valid_to) : t('rates.open')}</p>
        <section>
          <div className="mb-1 flex items-center justify-between"><h3 className="font-semibold">{t('rates.rentRates')}</h3>{editable && <Button size="sm" variant="secondary" icon={<Plus className="h-4 w-4" />} onClick={() => setRentForm({ replacing: null })}>{t('rates.addRentRate')}</Button>}</div>
          {rent.isPending ? <Spinner /> : <table className="min-w-full text-xs"><thead className="text-left text-slate-500"><tr><th className="py-1">{t('billing.storageType')}</th><th>{t('rates.tempBand')}</th><th className="text-right">{t('billing.rate')}</th><th>{t('rates.validity')}</th><th /></tr></thead>
            <tbody>{(rent.data ?? []).map((r) => <tr key={r.id} className="border-t border-slate-100"><td className="py-1">{t(`storageType.${r.storage_type}`)}</td><td>{r.temp_min !== null ? `${r.temp_min}…${r.temp_max} °C` : '—'}</td>
              <td className="text-right">{formatINR(r.rate_paise)} / {r.basis === 'PER_M3' ? 'm³' : t('rates.brigade')}</td><td>{formatDate(r.valid_from)} – {r.valid_to ? formatDate(r.valid_to) : t('rates.open')} {status(r)} {usedBadge(r.id)}</td><td>{actions('rent_rates', r)}</td></tr>)}</tbody></table>}
        </section>
        <section>
          <div className="mb-1 flex items-center justify-between"><h3 className="font-semibold">{t('rates.labourRates')}</h3>{editable && <Button size="sm" variant="secondary" icon={<Plus className="h-4 w-4" />} onClick={() => setLabourForm({ replacing: null })}>{t('rates.addLabourRate')}</Button>}</div>
          {labour.isPending ? <Spinner /> : <table className="min-w-full text-xs"><thead className="text-left text-slate-500"><tr><th className="py-1">{t('rates.activity')}</th><th>{t('rates.basis')}</th><th className="text-right">{t('billing.rate')}</th><th>{t('rates.validity')}</th><th /></tr></thead>
            <tbody>{(labour.data ?? []).map((r) => <tr key={r.id} className="border-t border-slate-100"><td className="py-1">{t(`labourActivity.${r.activity}`)}</td><td>{t(`labourBasis.${r.basis}`)}</td><td className="text-right">{formatINR(r.rate_paise)}</td>
              <td>{formatDate(r.valid_from)} – {r.valid_to ? formatDate(r.valid_to) : t('rates.open')} {status(r)} {usedBadge(r.id)}</td><td>{actions('labour_rates', r)}</td></tr>)}</tbody></table>}
        </section>
      </div>
      {rentForm && <RentRateForm card={card} replacing={rentForm.replacing} onClose={() => setRentForm(null)} />}
      {labourForm && <LabourRateForm card={card} replacing={labourForm.replacing} onClose={() => setLabourForm(null)} />}
    </Modal>
  )
}

function CardsTab({ editable }: { editable: boolean }) {
  const { t } = useTranslation()
  const cards = useQuery({ queryKey: ['rate_cards'], queryFn: async () => { const { data, error } = await supabase.from('rate_cards').select('*').is('deleted_at', null).order('scope').order('name'); if (error) throw error; return data } })
  const clients = useClients(); const groups = useClientGroups(); const warehouses = useWarehouses()
  const [creating, setCreating] = useState(false)
  const [openId, setOpenId] = useState<string | null>(null)
  const target = (c: RateCard) => c.scope === 'CLIENT' ? clients.data?.find((x) => x.id === c.client_id)?.company_name : c.scope === 'GROUP' ? groups.data?.find((x) => x.id === c.group_id)?.name : c.scope === 'WAREHOUSE' ? warehouses.data?.find((x) => x.id === c.warehouse_id)?.code : t('rates.everyone')
  const open = cards.data?.find((c) => c.id === openId)
  return (
    <Card>
      <div className="flex items-center justify-between border-b border-slate-200 p-3"><p className="text-sm text-slate-500">{t('rates.cardsHelp')}</p>{editable && <Button icon={<Plus className="h-4 w-4" />} onClick={() => setCreating(true)}>{t('rates.newCard')}</Button>}</div>
      {cards.isPending ? <div className="flex justify-center p-6"><Spinner /></div> : (
        <table className="min-w-full divide-y divide-slate-100 text-sm"><thead className="text-left text-xs text-slate-500"><tr><th className="px-3 py-2">{t('common.name')}</th><th className="px-3 py-2">{t('rates.scope')}</th><th className="px-3 py-2">{t('rates.appliesTo')}</th><th className="px-3 py-2">{t('rates.validity')}</th><th /></tr></thead>
          <tbody>{(cards.data ?? []).map((c) => <tr key={c.id}><td className="px-3 py-2 font-medium">{c.name}</td><td className="px-3 py-2">{t(`rates.scope${c.scope}`)}</td><td className="px-3 py-2">{target(c)}</td>
            <td className="px-3 py-2">{formatDate(c.valid_from)} – {c.valid_to ? formatDate(c.valid_to) : t('rates.open')}</td>
            <td className="px-3 py-2"><Button size="sm" variant="ghost" icon={<Pencil className="h-4 w-4" />} onClick={() => setOpenId(c.id)}>{editable ? t('common.edit') : t('common.view')}</Button></td></tr>)}</tbody></table>)}
      {creating && <CardForm onClose={() => setCreating(false)} />}
      {open && <CardEditor card={open} editable={editable} onClose={() => setOpenId(null)} />}
    </Card>
  )
}

export function RatesPage() {
  const { t } = useTranslation()
  const { profile } = useAuth()
  const editable = canWrite(profile?.role, 'rates')
  return (
    <div>
      <PageHeader title={t('rates.title')} />
      {!editable && <p className="mb-3 rounded-lg bg-slate-50 p-3 text-sm text-slate-600">{t('common.readOnly')}</p>}
      <CardsTab editable={editable} />
    </div>
  )
}
