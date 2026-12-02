import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import type { ColumnDef } from '@tanstack/react-table'
import { ArrowLeft, Boxes, Building, Grid3x3, KeyRound, Package, Pencil, Plus, Trash2, Truck, Users } from 'lucide-react'
import { useMemo, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useParams } from 'react-router-dom'
import { toast } from 'sonner'
import { useAuth } from '../../auth/AuthProvider'
import { canAccess, canWrite } from '../../auth/roles'
import { Button } from '../../components/ui/Button'
import { DataTable } from '../../components/ui/DataTable'
import { Field, Input, Select } from '../../components/ui/Field'
import { ConfirmDialog, Modal } from '../../components/ui/Modal'
import { Badge, Card, EmptyState, ErrorState, PageHeader, Toolbar } from '../../components/ui/misc'
import { FullPageSpinner } from '../../components/ui/Spinner'
import { errorMessage } from '../../lib/errors'
import { supabase } from '../../lib/supabase'
import type { Client } from '../../lib/types'
import { ClientForm } from '../clients/ClientsPage'
import { ClientLoginDialog } from '../clients/ClientLoginDialog'
import { CompaniesDialog } from '../clients/CompaniesDialog'
import { clientToForm, emptyClient, type ClientFormOutput } from '../clients/schema'
import { GatePage } from '../gate/GatePage'
import { qk, useClients, useWarehouses } from '../shared/queries'
import { SlotBuilderPage } from '../slots/SlotBuilderPage'
import { StockPage } from '../stock/StockPage'
import { ZonesPage } from '../zones/ZonesPage'
import { toFormValues, toPayload, type WarehouseFormOutput } from './schema'
import { WarehouseForm } from './WarehouseForm'

type Tab = 'zones' | 'slots' | 'clients' | 'stock' | 'gate'
const CLIENT_TONE = { ACTIVE: 'green', ON_HOLD: 'amber', INACTIVE: 'gray' } as const

type UntypedClientWarehouses = {
  from: (t: string) => {
    select: (c: string) => {
      eq: (k: string, v: string) => Promise<{ data: Record<string, string>[] | null; error: Error | null }>
    }
  }
  rpc: (fn: string, args: object) => Promise<{ error: { message: string } | null }>
}

async function linkClientToWarehouse(clientId: string, warehouseId: string, link: boolean) {
  const sb = supabase as unknown as UntypedClientWarehouses
  const { data, error } = await sb.from('client_warehouses').select('warehouse_id').eq('client_id', clientId)
  if (error) throw error
  const existing = (data ?? []).map((r) => r.warehouse_id)
  const next = link
    ? Array.from(new Set([...existing, warehouseId]))
    : existing.filter((id) => id !== warehouseId)
  const { error: rpcError } = await sb.rpc('set_client_warehouses', { p_client_id: clientId, p_warehouse_ids: next })
  if (rpcError) throw rpcError
}

function WarehouseClientsTab({ warehouseId }: { warehouseId: string }) {
  const { t } = useTranslation()
  const { profile } = useAuth()
  const isAdmin = profile?.role === 'SUPER_ADMIN'
  const canEdit = canWrite(profile?.role, 'clients')
  const qc = useQueryClient()
  const allClients = useClients()
  const [search, setSearch] = useState('')
  const [assignOpen, setAssignOpen] = useState(false)
  const [selectedClientId, setSelectedClientId] = useState('')
  const [editing, setEditing] = useState<Client | 'new' | null>(null)
  const [companiesFor, setCompaniesFor] = useState<Client | null>(null)
  const [loginFor, setLoginFor] = useState<Client | null>(null)
  const [unlinking, setUnlinking] = useState<Client | null>(null)

  const linked = useQuery({
    queryKey: ['client_warehouses', 'by_warehouse', warehouseId],
    queryFn: async () => {
      const sb = supabase as unknown as UntypedClientWarehouses
      const { data, error } = await sb.from('client_warehouses').select('client_id').eq('warehouse_id', warehouseId)
      if (error) throw error
      return new Set((data ?? []).map((r) => r.client_id))
    },
  })

  const warehouseClients = useMemo(
    () => (allClients.data ?? []).filter((c) => linked.data?.has(c.id)),
    [allClients.data, linked.data],
  )
  const unassignedClients = useMemo(
    () => (allClients.data ?? []).filter((c) => !linked.data?.has(c.id)),
    [allClients.data, linked.data],
  )

  const invalidate = () => {
    void qc.invalidateQueries({ queryKey: qk.clients })
    void qc.invalidateQueries({ queryKey: ['client_warehouses'] })
  }

  const saveClient = useMutation({
    mutationFn: async (v: ClientFormOutput) => {
      const { login_password: _, ...row } = v
      if (editing && editing !== 'new') {
        const { error } = await supabase.from('clients').update(row).eq('id', editing.id)
        if (error) throw error
        return
      }
      const { data, error } = await supabase.from('clients').insert(row).select('id').single()
      if (error) throw error
      await linkClientToWarehouse(data.id, warehouseId, true)
    },
    onSuccess: () => {
      toast.success(editing === 'new' ? t('clients.added') : t('clients.updated'))
      setEditing(null)
      invalidate()
    },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  const assign = useMutation({
    mutationFn: async (clientId: string) => linkClientToWarehouse(clientId, warehouseId, true),
    onSuccess: () => {
      toast.success(t('common.saved'))
      setAssignOpen(false)
      setSelectedClientId('')
      invalidate()
    },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  const unlink = useMutation({
    mutationFn: async (client: Client) => linkClientToWarehouse(client.id, warehouseId, false),
    onSuccess: () => {
      toast.success(t('common.saved'))
      setUnlinking(null)
      invalidate()
    },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  const columns = useMemo<ColumnDef<Client>[]>(() => [
    { accessorKey: 'code', header: t('common.code'), cell: (c) => <span className="font-mono">{c.getValue<string>()}</span> },
    { accessorKey: 'company_name', header: t('clients.companyName'), cell: (c) => <span className="font-medium">{c.getValue<string>()}</span> },
    { accessorKey: 'gstin', header: 'GSTIN', cell: (c) => <span className="font-mono text-xs">{c.getValue<string | null>() ?? '—'}</span> },
    { accessorKey: 'status', header: t('common.status'), cell: (c) => <Badge tone={CLIENT_TONE[c.getValue<Client['status']>()]}>{t(`clientStatus.${c.getValue<string>()}`)}</Badge> },
    {
      id: 'actions',
      header: t('common.actions'),
      cell: ({ row }) => (
        <div className="flex flex-wrap gap-1">
          {canEdit && <Button size="sm" variant="ghost" icon={<Pencil className="h-4 w-4" />} onClick={() => setEditing(row.original)}>{t('common.edit')}</Button>}
          <Button size="sm" variant="ghost" icon={<Building className="h-4 w-4" />} onClick={() => setCompaniesFor(row.original)}>{t('companies.title')}</Button>
          {isAdmin && <Button size="sm" variant="ghost" icon={<KeyRound className="h-4 w-4" />} onClick={() => setLoginFor(row.original)}>{t('clients.createLogin')}</Button>}
          {isAdmin && <Button size="sm" variant="ghost" icon={<Trash2 className="h-4 w-4" />} onClick={() => setUnlinking(row.original)}>{t('common.remove')}</Button>}
        </div>
      ),
    },
  ], [t, canEdit, isAdmin])

  return (
    <div>
      <Card>
        <Toolbar>
          <Input placeholder={t('common.search')} value={search} onChange={(e) => setSearch(e.target.value)} className="sm:w-72" aria-label={t('common.search')} />
          {canEdit && (
            <div className="ml-auto flex flex-wrap gap-2">
              {unassignedClients.length > 0 && (
                <Button variant="secondary" onClick={() => setAssignOpen(true)}>
                  Assign Existing Client
                </Button>
              )}
              <Button icon={<Plus className="h-4 w-4" />} onClick={() => setEditing('new')}>
                {t('clients.add')}
              </Button>
            </div>
          )}
        </Toolbar>
        <DataTable
          data={warehouseClients}
          columns={columns}
          loading={allClients.isPending || linked.isPending}
          error={allClients.error || linked.error ? t('common.error') : null}
          onRetry={() => { void allClients.refetch(); void linked.refetch() }}
          search={search}
        />
      </Card>

      {editing && (
        <ClientForm
          title={editing === 'new' ? t('clients.add') : t('clients.edit')}
          initial={editing === 'new' ? emptyClient : clientToForm(editing)}
          saving={saveClient.isPending}
          onClose={() => setEditing(null)}
          onSubmit={(v) => saveClient.mutate(v)}
        />
      )}

      {assignOpen && (
        <Modal
          open
          title="Assign Existing Client"
          onClose={() => setAssignOpen(false)}
          footer={
            <>
              <Button variant="secondary" onClick={() => setAssignOpen(false)}>{t('common.cancel')}</Button>
              <Button disabled={!selectedClientId} loading={assign.isPending} onClick={() => selectedClientId && assign.mutate(selectedClientId)}>
                {t('common.save')}
              </Button>
            </>
          }
        >
          <Field label={t('common.client')} htmlFor="assign-client">
            <Select id="assign-client" value={selectedClientId} onChange={(e) => setSelectedClientId(e.target.value)}>
              <option value="">{t('common.select')}</option>
              {unassignedClients.map((c) => (
                <option key={c.id} value={c.id}>{c.code} · {c.company_name}</option>
              ))}
            </Select>
          </Field>
        </Modal>
      )}

      {companiesFor && <CompaniesDialog clientId={companiesFor.id} clientName={companiesFor.company_name} onClose={() => setCompaniesFor(null)} />}
      {loginFor && <ClientLoginDialog clientId={loginFor.id} clientName={loginFor.company_name} onClose={() => setLoginFor(null)} />}
      <ConfirmDialog
        open={!!unlinking}
        title={t('common.remove')}
        message={unlinking ? `Remove ${unlinking.company_name} from this warehouse?` : ''}
        danger
        loading={unlink.isPending}
        onConfirm={() => unlinking && unlink.mutate(unlinking)}
        onClose={() => setUnlinking(null)}
      />
    </div>
  )
}

export function WarehouseDetailPage() {
  const { id } = useParams<{ id: string }>()
  const { t } = useTranslation()
  const { profile } = useAuth()
  const writable = canWrite(profile?.role, 'warehouses')
  const qc = useQueryClient()
  const warehouses = useWarehouses()
  const [tab, setTab] = useState<Tab>('zones')
  const [editingWarehouse, setEditingWarehouse] = useState(false)

  const saveWarehouse = useMutation({
    mutationFn: async (v: WarehouseFormOutput) => {
      if (!id) return
      const { error } = await supabase.from('warehouses').update(toPayload(v)).eq('id', id)
      if (error) throw error
    },
    onSuccess: () => {
      toast.success(t('warehouses.updated'))
      setEditingWarehouse(false)
      void qc.invalidateQueries({ queryKey: qk.warehouses })
      void qc.invalidateQueries({ queryKey: qk.summary })
    },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  if (warehouses.isPending) return <FullPageSpinner />
  if (warehouses.error) return <ErrorState message={t('common.error')} onRetry={() => warehouses.refetch()} retryLabel={t('common.retry')} />

  const warehouse = (warehouses.data ?? []).find((w) => w.id === id)
  if (!warehouse) {
    return (
      <Card className="p-6">
        <EmptyState message={t('common.noResults')} />
        <div className="mt-4 flex justify-center">
          <Link to="/warehouses"><Button variant="secondary" icon={<ArrowLeft className="h-4 w-4" />}>{t('warehouses.title')}</Button></Link>
        </div>
      </Card>
    )
  }

  const place = [warehouse.address_line1, warehouse.city, warehouse.state].filter(Boolean).join(', ')
  const tabs: { key: Tab; label: string; icon: React.ReactNode }[] = [
    { key: 'zones', label: t('nav.zones'), icon: <Grid3x3 className="h-4 w-4" /> },
    { key: 'slots', label: t('nav.slots'), icon: <Boxes className="h-4 w-4" /> },
    { key: 'clients', label: t('nav.clients'), icon: <Users className="h-4 w-4" /> },
    ...(canAccess(profile?.role, 'stock') ? [{ key: 'stock' as const, label: t('nav.stock'), icon: <Package className="h-4 w-4" /> }] : []),
    ...(canAccess(profile?.role, 'gate') ? [{ key: 'gate' as const, label: t('nav.gate'), icon: <Truck className="h-4 w-4" /> }] : []),
  ]

  return (
    <div className="space-y-6">
      <PageHeader
        title={`${warehouse.code} · ${warehouse.name}`}
        subtitle={place || undefined}
        actions={
          <div className="flex flex-wrap items-center gap-2">
            <Badge tone={warehouse.is_active ? 'green' : 'gray'}>
              {warehouse.is_active ? t('common.active') : t('common.inactive')}
            </Badge>
            {writable && (
              <Button variant="secondary" icon={<Pencil className="h-4 w-4" />} onClick={() => setEditingWarehouse(true)}>
                {t('common.edit')}
              </Button>
            )}
            <Link to="/warehouses">
              <Button variant="secondary" icon={<ArrowLeft className="h-4 w-4" />}>{t('warehouses.title')}</Button>
            </Link>
          </div>
        }
      />

      <div className="flex flex-wrap gap-2 border-b border-slate-200 pb-3" role="tablist">
        {tabs.map((item) => (
          <button
            key={item.key}
            type="button"
            role="tab"
            aria-selected={tab === item.key}
            onClick={() => setTab(item.key)}
            className={`inline-flex items-center gap-2 rounded-full px-4 py-2 text-sm font-semibold transition-colors ${
              tab === item.key
                ? 'bg-[#FF315F] text-white shadow-[var(--shadow-pink)]'
                : 'bg-white text-[#78879A] hover:bg-[#F7F8FA] hover:text-[#17191F]'
            }`}
          >
            {item.icon}
            {item.label}
          </button>
        ))}
      </div>

      {tab === 'zones' && <ZonesPage warehouseId={warehouse.id} embedded />}
      {tab === 'slots' && <SlotBuilderPage warehouseId={warehouse.id} embedded />}
      {tab === 'clients' && <WarehouseClientsTab warehouseId={warehouse.id} />}
      {tab === 'stock' && <StockPage warehouseId={warehouse.id} embedded />}
      {tab === 'gate' && <GatePage warehouseId={warehouse.id} embedded />}

      {editingWarehouse && (
        <WarehouseForm
          open
          title={t('warehouses.edit')}
          initial={toFormValues(warehouse)}
          saving={saveWarehouse.isPending}
          onClose={() => setEditingWarehouse(false)}
          onSubmit={(v) => saveWarehouse.mutate(v)}
        />
      )}
    </div>
  )
}
