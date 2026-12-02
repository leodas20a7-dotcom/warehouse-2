import { zodResolver } from '@hookform/resolvers/zod'
import { useMutation, useQueryClient } from '@tanstack/react-query'
import type { ColumnDef } from '@tanstack/react-table'
import { Building, KeyRound, Pencil, Plus } from 'lucide-react'
import { useMemo, useState } from 'react'
import { useForm } from 'react-hook-form'
import { useTranslation } from 'react-i18next'
import { toast } from 'sonner'
import { useAuth } from '../../auth/AuthProvider'
import { Button } from '../../components/ui/Button'
import { DataTable } from '../../components/ui/DataTable'
import { Field, Input, Select } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { Badge, Card, PageHeader, Toolbar } from '../../components/ui/misc'
import { errorMessage } from '../../lib/errors'
import { gstinPan, gstinStateCode } from '../../lib/gstin'
import { supabase } from '../../lib/supabase'
import type { Client } from '../../lib/types'
import { qk, useClients } from '../shared/queries'
import { ClientLoginDialog } from './ClientLoginDialog'
import { ClientWarehousesDialog } from './ClientWarehousesDialog'
import { CompaniesDialog } from './CompaniesDialog'
import { clientSchema, clientToForm, emptyClient, type ClientFormInput, type ClientFormOutput } from './schema'

const TONE = { ACTIVE: 'green', ON_HOLD: 'amber', INACTIVE: 'gray' } as const

export function ClientForm({ initial, title, saving, onClose, onSubmit }: {
  initial: ClientFormInput; title: string; saving: boolean; onClose: () => void; onSubmit: (v: ClientFormOutput) => void
}) {
  const { t } = useTranslation()
  const { register, handleSubmit, watch, formState: { errors } } = useForm<ClientFormInput, unknown, ClientFormOutput>({
    resolver: zodResolver(clientSchema), defaultValues: initial,
  })
  const gstin = (watch('gstin') ?? '').toUpperCase()
  const code = gstinStateCode(gstin)
  return (
    <Modal open title={title} onClose={onClose} footer={
      <>
        <Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
        <Button type="submit" form="client-form" loading={saving}>{t('common.save')}</Button>
      </>
    }>
      <form id="client-form" onSubmit={handleSubmit(onSubmit)} className="space-y-5" noValidate>
        <Field label={t('clients.companyName')} htmlFor="cf-company_name" error={errors.company_name?.message}>
          <Input id="cf-company_name" {...register('company_name')} />
        </Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="GSTIN" htmlFor="cf-gstin" optional error={errors.gstin?.message}
            hint={code && /^\d{2}$/.test(code) ? `${t('clients.stateCode')}: ${code}${gstinPan(gstin) ? ` · PAN ${gstinPan(gstin)}` : ''}` : t('clients.gstinHelp')}>
            <Input id="cf-gstin" maxLength={15} className="uppercase" aria-invalid={!!errors.gstin} {...register('gstin')} />
          </Field>
          <Field label={t('common.phone')} htmlFor="cf-phone" optional error={errors.phone?.message}>
            <Input id="cf-phone" type="tel" inputMode="tel" {...register('phone')} />
          </Field>
          <Field label={t('common.email')} htmlFor="cf-email" optional error={errors.email?.message}>
            <Input id="cf-email" type="email" inputMode="email" {...register('email')} />
          </Field>
          <Field label={t('common.status')} htmlFor="cf-status">
            <Select id="cf-status" {...register('status')}>
              <option value="ACTIVE">{t('clientStatus.ACTIVE')}</option>
              <option value="INACTIVE">{t('clientStatus.INACTIVE')}</option>
            </Select>
          </Field>
        </div>
      </form>
    </Modal>
  )
}

export function ClientsPage() {
  const { t, i18n } = useTranslation()
  const lang = i18n.resolvedLanguage
  const { profile } = useAuth()
  const isAdmin = profile?.role === 'SUPER_ADMIN'
  const canEdit = profile?.role === 'SUPER_ADMIN'
  const qc = useQueryClient()
  const list = useClients()
  const [search, setSearch] = useState('')
  const [statusFilter, setStatusFilter] = useState('')
  const [editing, setEditing] = useState<Client | 'new' | null>(null)
  const [companiesFor, setCompaniesFor] = useState<Client | null>(null)
  const [warehousesFor, setWarehousesFor] = useState<Client | null>(null)
  const [loginFor, setLoginFor] = useState<Client | null>(null)

  const save = useMutation({
    mutationFn: async (v: ClientFormOutput) => {
      const { login_password: _, ...row } = v
      const res = editing && editing !== 'new'
        ? await supabase.from('clients').update(row).eq('id', editing.id)
        : await supabase.from('clients').insert(row)
      if (res.error) throw res.error
    },
    onSuccess: () => { toast.success(editing === 'new' ? t('clients.added') : t('clients.updated')); setEditing(null); void qc.invalidateQueries({ queryKey: qk.clients }) },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  const rows = useMemo(() => (list.data ?? []).filter((c) => !statusFilter || c.status === statusFilter), [list.data, statusFilter])

  const columns = useMemo<ColumnDef<Client>[]>(() => [
    { accessorKey: 'code', header: t('common.code'), cell: (c) => <span className="font-mono">{c.getValue<string>()}</span> },
    { accessorKey: 'company_name', header: t('clients.companyName'), cell: (c) => <span className="font-medium">{c.getValue<string>()}</span> },
    { accessorKey: 'gstin', header: 'GSTIN', cell: (c) => <span className="font-mono text-xs">{c.getValue<string | null>() ?? '—'}</span> },
    { accessorKey: 'status', header: t('common.status'), cell: (c) => <Badge tone={TONE[c.getValue<Client['status']>()]}>{t(`clientStatus.${c.getValue<string>()}`)}</Badge> },
    {
      id: 'actions', header: t('common.actions'),
      cell: ({ row }) => (
        <div className="flex gap-1">
          {canEdit && <Button size="sm" variant="ghost" icon={<Pencil className="h-4 w-4" />} onClick={() => setEditing(row.original)}>{t('common.edit')}</Button>}
          <Button size="sm" variant="ghost" icon={<Building className="h-4 w-4" />} onClick={() => setCompaniesFor(row.original)}>{t('companies.title')}</Button>
          {isAdmin && <Button size="sm" variant="ghost" onClick={() => setWarehousesFor(row.original)}>{t('clients.warehouses')}</Button>}
          {isAdmin && (
            <Button size="sm" variant="ghost" icon={<KeyRound className="h-4 w-4" />} onClick={() => setLoginFor(row.original)}>{t('clients.createLogin')}</Button>
          )}
        </div>
      ),
    },
  ], [t, lang, isAdmin, canEdit])

  return (
    <div>
      <PageHeader title={t('clients.title')} actions={canEdit && <Button icon={<Plus className="h-4 w-4" />} onClick={() => setEditing('new')}>{t('clients.add')}</Button>} />
      <Card>
        <Toolbar>
          <Input placeholder={t('common.search')} value={search} onChange={(e) => setSearch(e.target.value)} className="sm:w-72" aria-label={t('common.search')} />
          <Select aria-label={t('common.status')} value={statusFilter} onChange={(e) => setStatusFilter(e.target.value)} className="sm:w-44">
            <option value="">{t('common.all')}</option>
            <option value="ACTIVE">{t('clientStatus.ACTIVE')}</option>
            <option value="INACTIVE">{t('clientStatus.INACTIVE')}</option>
          </Select>
        </Toolbar>
        <DataTable data={rows} columns={columns} loading={list.isPending} error={list.error ? t('common.error') : null}
          onRetry={() => list.refetch()} search={search} filtered={!!statusFilter} emptyMessage={t('clients.empty')} />
      </Card>
      {editing && (
        <ClientForm
          title={editing === 'new' ? t('clients.add') : t('clients.edit')}
          initial={editing === 'new' ? emptyClient : clientToForm(editing)}
          saving={save.isPending}
          onClose={() => setEditing(null)}
          onSubmit={(v) => save.mutate(v)}
        />
      )}
      {warehousesFor && <ClientWarehousesDialog clientId={warehousesFor.id} clientName={warehousesFor.company_name} onClose={() => setWarehousesFor(null)} />}
      {companiesFor && <CompaniesDialog clientId={companiesFor.id} clientName={companiesFor.company_name} onClose={() => setCompaniesFor(null)} />}
      {loginFor && (
        <ClientLoginDialog
          clientId={loginFor.id}
          clientName={loginFor.company_name}
          defaults={{ full_name: loginFor.contact_name ?? '', email: loginFor.email ?? '', phone: loginFor.phone ?? '' }}
          onClose={() => setLoginFor(null)}
        />
      )}
    </div>
  )
}
