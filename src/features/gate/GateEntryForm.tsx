import { zodResolver } from '@hookform/resolvers/zod'
import { Plus, Trash2 } from 'lucide-react'
import { useState } from 'react'
import { useForm } from 'react-hook-form'
import { useTranslation } from 'react-i18next'
import { Button } from '../../components/ui/Button'
import { Field, Input, Select, Textarea } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { useClients, useCompanies, useWarehouses } from '../shared/queries'
import { QuickClient, QuickCompany } from './QuickAdd'
import { gateEntrySchema, type GateFormInput, type GateFormOutput } from './schema'

export interface QuickGateLine {
  key: string
  item_name: string
  declared_qty: string
  unit: string
}

/** Simplified gate entry form: Warehouse, Client, Company, Lorry + inline load lines. */
export function GateEntryForm({ initial, saving, onClose, onSubmit }: {
  initial: GateFormInput; saving: boolean; onClose: () => void; onSubmit: (v: GateFormOutput, lines: QuickGateLine[]) => void
}) {
  const { t } = useTranslation()
  const clients = useClients()
  const warehouses = useWarehouses()
  const { register, handleSubmit, watch, setValue, formState: { errors } } = useForm<GateFormInput, unknown, GateFormOutput>({
    resolver: zodResolver(gateEntrySchema), defaultValues: initial,
  })
  const clientId = watch('client_id')
  const companies = useCompanies(clientId || '')
  const inward = initial.direction === 'INWARD'
  const [adding, setAdding] = useState<'client' | 'company' | null>(null)
  const [lines, setLines] = useState<QuickGateLine[]>([])
  const setLine = (k: string, patch: Partial<QuickGateLine>) => setLines((ls) => ls.map((l) => (l.key === k ? { ...l, ...patch } : l)))
  const big = 'h-12 text-base'

  return (
    <Modal open size="lg" title={inward ? t('gate.addInward') : t('gate.addOutward')} onClose={onClose} footer={
      <>
        <Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
        <Button type="submit" form="gate-form" loading={saving} className="h-11 px-6 text-base">{t('gate.record')}</Button>
      </>
    }>
      <form id="gate-form" onSubmit={handleSubmit((v) => onSubmit(v, lines.filter((l) => l.item_name.trim() && Number(l.declared_qty) > 0)))} className="space-y-4" noValidate>
        <input type="hidden" {...register('direction')} />
        <div className="grid gap-4 sm:grid-cols-2">
          {(warehouses.data?.filter((w) => w.is_active).length ?? 0) > 1 ? (
            <Field label={t('common.warehouse')} htmlFor="ge-warehouse_id" error={errors.warehouse_id?.message} className="sm:col-span-2">
              <Select id="ge-warehouse_id" className={big} {...register('warehouse_id')}>
                <option value="">{t('common.select')}</option>
                {warehouses.data?.filter((w) => w.is_active).map((w) => <option key={w.id} value={w.id}>{w.code} · {w.name}</option>)}
              </Select>
            </Field>
          ) : (
            <input type="hidden" {...register('warehouse_id')} />
          )}
          <Field label={t('common.client')} htmlFor="ge-client_id" error={errors.client_id?.message}>
            <Select id="ge-client_id" className={big} {...register('client_id')}>
              <option value="">{t('common.select')}</option>
              {clients.data?.filter((c) => c.status === 'ACTIVE').map((c) => <option key={c.id} value={c.id}>{c.code} · {c.company_name}</option>)}
            </Select>
            <button type="button" className="mt-1 text-sm font-medium text-brand-700 hover:underline" onClick={() => setAdding('client')}>+ {t('gate.newClient')}</button>
          </Field>
          <Field label={inward ? t('gate.fromCompany') : t('gate.toCompany')} htmlFor="ge-company_id" optional error={errors.company_id?.message}>
            <Select id="ge-company_id" className={big} {...register('company_id')}>
              <option value="">{t('common.select')}</option>
              {companies.data?.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </Select>
            {clientId && <button type="button" className="mt-1 text-sm font-medium text-brand-700 hover:underline" onClick={() => setAdding('company')}>+ {t('gate.newCompany')}</button>}
          </Field>
          <Field label={t('gate.lorryNumber')} htmlFor="ge-lorry_number" error={errors.lorry_number?.message}>
            <Input id="ge-lorry_number" className={`${big} uppercase font-mono`} {...register('lorry_number')} />
          </Field>
          <Field label={t('common.notes')} htmlFor="ge-remarks" optional className="sm:col-span-2">
            <Textarea id="ge-remarks" {...register('remarks')} />
          </Field>
        </div>
        {inward && (
          <div className="space-y-2 rounded-lg border border-slate-200 p-3">
            <div className="flex items-center justify-between">
              <span className="text-sm font-medium">{t('gate.loadLines')} <span className="text-xs font-normal text-slate-500">({t('common.optional')})</span></span>
              <Button type="button" size="sm" variant="secondary" icon={<Plus className="h-4 w-4" />}
                onClick={() => setLines((ls) => [...ls, { key: crypto.randomUUID(), item_name: '', declared_qty: '', unit: 'BOX' }])}>{t('gate.addLine')}</Button>
            </div>
            {lines.map((l) => (
              <div key={l.key} className="grid grid-cols-[2fr_1fr_1fr_auto] gap-2">
                <Input aria-label={t('common.item')} placeholder={t('common.item')} value={l.item_name} onChange={(e) => setLine(l.key, { item_name: e.target.value })} />
                <Input aria-label={t('gate.declaredQty')} placeholder={t('gate.declaredQty')} inputMode="decimal" value={l.declared_qty} onChange={(e) => setLine(l.key, { declared_qty: e.target.value })} />
                <Input aria-label={t('common.unit')} placeholder={t('common.unit')} value={l.unit} onChange={(e) => setLine(l.key, { unit: e.target.value })} />
                <Button type="button" variant="ghost" size="sm" aria-label={t('common.remove')} icon={<Trash2 className="h-4 w-4" />} onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))} />
              </div>
            ))}
          </div>
        )}
      </form>
      {adding === 'client' && <QuickClient onClose={() => setAdding(null)} onCreated={(id) => { setValue('client_id', id); setAdding(null) }} />}
      {adding === 'company' && clientId && <QuickCompany clientId={clientId} onClose={() => setAdding(null)} onCreated={(id) => { setValue('company_id', id); setAdding(null) }} />}
    </Modal>
  )
}
