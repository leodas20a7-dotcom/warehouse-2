import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowLeft, CheckCircle2, Circle, Truck } from 'lucide-react'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { toast } from 'sonner'
import { useAuth } from '../../auth/AuthProvider'
import { canOperate } from '../../auth/roles'
import { Button } from '../../components/ui/Button'
import { Field, Input, Select } from '../../components/ui/Field'
import { Badge, Card, ErrorState, PageHeader } from '../../components/ui/misc'
import { FullPageSpinner } from '../../components/ui/Spinner'
import { errorMessage } from '../../lib/errors'
import { formatDate, formatNumber } from '../../lib/format'
import { supabase } from '../../lib/supabase'
import { normaliseLorry } from '../gate/schema'
import { DISPATCH_TONE } from './DispatchPage'
import { allPicked } from './picking'

export function DispatchDetailPage() {
  const { id = '' } = useParams()
  const { t, i18n } = useTranslation()
  const lang = i18n.resolvedLanguage
  const navigate = useNavigate()
  const qc = useQueryClient()
  const { profile } = useAuth()
  const operate = canOperate(profile?.role)
  const [gateChoice, setGateChoice] = useState('')
  const [lorryNumber, setLorryNumber] = useState('')

  const data = useQuery({
    queryKey: ['dispatch', id],
    queryFn: async () => {
      const r = await supabase.from('dispatch_requests').select('*').eq('id', id).single()
      if (r.error) throw r.error
      const [lines, picks, client, company, gates] = await Promise.all([
        supabase.from('dispatch_request_lines').select('*').eq('request_id', id).is('deleted_at', null).order('line_no'),
        supabase.from('dispatch_picks').select('*').eq('request_id', id).order('pick_seq'),
        supabase.from('clients').select('company_name, pick_rule').eq('id', r.data.client_id).single(),
        supabase.from('company_master').select('name').eq('id', r.data.to_company_id).single(),
        supabase.from('gate_entries').select('id, gate_pass_no, lorry_number, status').eq('direction', 'OUTWARD').eq('client_id', r.data.client_id)
          .eq('warehouse_id', r.data.warehouse_id).in('status', ['AT_GATE', 'LOADING']).is('deleted_at', null),
      ])
      if (lines.error) throw lines.error
      return { request: r.data, lines: lines.data, picks: picks.data ?? [], client: client.data, company: company.data, gates: gates.data ?? [] }
    },
  })
  const fail = async (e: unknown) => toast.error(await errorMessage(e))
  const refresh = () => { void qc.invalidateQueries({ queryKey: ['dispatch', id] }); void qc.invalidateQueries({ queryKey: ['dispatch_requests'] }) }

  const pickAll = useMutation({
    mutationFn: async () => {
      const remaining = data.data!.picks.filter((p) => !p.picked)
      for (const p of remaining) {
        const { error } = await supabase.rpc('record_pick_scan', { p_pick_id: p.id, p_code: `WMS:STOCK:${p.stock_item_id}` })
        if (error) throw error
      }
    },
    onSuccess: () => { refresh() },
    onError: fail,
  })

  const confirm = useMutation({
    mutationFn: async () => {
      const { request } = data.data!
      let gateId = gateChoice
      if (!gateId || gateId === 'new') {
        const num = lorryNumber.trim() ? normaliseLorry(lorryNumber) : 'DIRECT'
        const { data: g, error } = await supabase.from('gate_entries').insert({
          direction: 'OUTWARD',
          warehouse_id: request.warehouse_id,
          client_id: request.client_id,
          company_id: request.to_company_id,
          lorry_number: num,
        }).select('id').single()
        if (error) throw error
        gateId = g.id
      }
      const { data: challanId, error } = await supabase.rpc('confirm_delivery_challan', {
        p_request_id: request.id,
        p_gate_entry_id: gateId,
        p_labour: [],
      })
      if (error) throw error
      return challanId
    },
    onSuccess: () => {
      toast.success(t('dispatch.confirmed'))
      for (const k of ['dispatch', 'dispatch_requests', 'challans', 'stock', 'gate_entries', 'v_zone_slot_summary']) void qc.invalidateQueries({ queryKey: [k] })
      navigate('/challans')
    },
    onError: fail,
  })

  if (data.isPending) return <FullPageSpinner />
  if (data.error || !data.data) return <ErrorState message={t('common.error')} onRetry={() => data.refetch()} retryLabel={t('common.retry')} />
  const { request, lines, picks, client, company, gates } = data.data
  const picking = operate && (request.status === 'APPROVED' || request.status === 'PICKING')
  const ready = allPicked(picks)
  const doneCount = picks.filter((p) => p.picked).length

  return (
    <div className="space-y-5">
      <Link to="/dispatch" className="inline-flex items-center gap-1 text-sm text-brand-700 hover:underline"><ArrowLeft className="h-4 w-4" />{t('common.back')}</Link>
      <PageHeader
        title={request.request_no ?? ''}
        subtitle={<span className="inline-flex flex-wrap items-center gap-2"><Badge tone={DISPATCH_TONE[request.status]}>{t(`dispatchStatus.${request.status}`)}</Badge>{client?.company_name} → {company?.name} · {formatDate(request.requested_date, lang)}</span>}
      />

      <Card>
        <h2 className="border-b border-slate-200 px-4 py-3 font-semibold">{t('dispatch.items')}</h2>
        <ul className="divide-y divide-slate-100 text-sm">
          {lines.map((l) => (
            <li key={l.id} className="flex justify-between px-4 py-2">
              <span>{l.line_no}. {l.item_name} {l.sku && <span className="font-mono text-xs text-slate-500">{l.sku}</span>} {l.batch_no && <Badge tone="gray">{l.batch_no}</Badge>}</span>
              <span className="font-semibold">{formatNumber(l.quantity, lang, 3)} {l.unit}</span>
            </li>
          ))}
        </ul>
        {request.decision_note && <p className="border-t border-slate-100 px-4 py-2 text-sm text-slate-600">{t('common.reason')}: {request.decision_note}</p>}
      </Card>

      {operate && picks.length > 0 && (
        <Card>
          <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-200 px-4 py-3">
            <h2 className="font-semibold">{t('dispatch.pickList')} <span className="ml-2 text-sm font-normal text-slate-500">{doneCount}/{picks.length}</span></h2>
            {picking && !ready && (
              <Button size="sm" icon={<CheckCircle2 className="h-4 w-4" />} loading={pickAll.isPending} onClick={() => pickAll.mutate()}>
                {t('dispatch.picked')} ({picks.length - doneCount})
              </Button>
            )}
          </div>
          <ul className="divide-y divide-slate-100">
            {picks.map((p) => (
              <li key={p.id} className="flex flex-wrap items-center gap-3 px-4 py-3" data-testid={`pick-${p.pick_seq}`}>
                {p.picked ? <CheckCircle2 className="h-5 w-5 text-emerald-600" aria-label={t('dispatch.picked')} /> : <Circle className="h-5 w-5 text-slate-300" aria-label={t('dispatch.toPick')} />}
                <div className="min-w-0 flex-1">
                  <div className="font-medium">{p.item_name} <span className="text-slate-500">{p.batch_no}</span></div>
                  <div className="text-xs text-slate-500">{t('common.slot')}: <span className="font-mono">{p.slot_code}</span>{p.expiry_date && ` · ${t('common.expiry')} ${formatDate(p.expiry_date, lang)}`}</div>
                </div>
                <div className="font-semibold">{formatNumber(p.quantity, lang, 3)}</div>
              </li>
            ))}
          </ul>
        </Card>
      )}

      {picking && ready && (
        <Card className="space-y-4 p-4">
          <h2 className="font-semibold">{t('dispatch.challanStep')}</h2>
          <div className="grid gap-4 sm:grid-cols-2">
            <Field label={t('dispatch.lorry')} htmlFor="dc-gate">
              <Select id="dc-gate" value={gateChoice} onChange={(e) => setGateChoice(e.target.value)}>
                <option value="">{t('dispatch.newLorry')}</option>
                {gates.map((g) => <option key={g.id} value={g.id}>{g.gate_pass_no} · {g.lorry_number}</option>)}
              </Select>
            </Field>
            {(!gateChoice || gateChoice === 'new') && (
              <Field label={t('gate.lorryNumber')} htmlFor="dc-lorry" optional>
                <Input id="dc-lorry" className="font-mono uppercase" placeholder="DIRECT" value={lorryNumber} onChange={(e) => setLorryNumber(e.target.value)} />
              </Field>
            )}
          </div>
          <div className="flex justify-end pt-2">
            <Button className="h-12 px-8 text-base" icon={<Truck className="h-5 w-5" />} loading={confirm.isPending} onClick={() => confirm.mutate()}>
              {t('dispatch.confirmChallan')}
            </Button>
          </div>
        </Card>
      )}
    </div>
  )
}
