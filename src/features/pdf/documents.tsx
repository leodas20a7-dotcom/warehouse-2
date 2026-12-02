import { Document, Image, Page, Path, Rect, StyleSheet, Svg, Text, View } from '@react-pdf/renderer'
import type {
  Client, Company, DeliveryChallan, DeliveryChallanLine, GateEntry, InwardReceipt, InwardReceiptLine, Warehouse,
} from '../../lib/types'
import { APP_TIME_ZONE } from '../../lib/format'
import type { Alert, AlertStock, ClientNotice, Invoice, InvoiceLine, InvoiceTaxLine, Sensor, Zone } from '../../lib/types'
import { sparkPath } from '../coldchain/common'
import { amountInWords, bpToPercent, formatIndian } from '../../lib/words'

// Documents are printed in English with the built-in Helvetica font (Tamil needs an embedded font; see README).
const s = StyleSheet.create({
  page: { padding: 28, fontSize: 9, fontFamily: 'Helvetica', color: '#0f172a' },
  head: { flexDirection: 'row', justifyContent: 'space-between', borderBottom: '1pt solid #1d5fa6', paddingBottom: 8, marginBottom: 10 },
  title: { fontSize: 15, fontWeight: 'bold', color: '#1d5fa6' },
  band: { flexDirection: 'row', justifyContent: 'space-between', backgroundColor: '#1d5fa6', color: '#ffffff', padding: 12, borderRadius: 4, marginBottom: 10 },
  bandTitle: { fontSize: 17, fontWeight: 'bold', color: '#ffffff', letterSpacing: 1 },
  bandText: { fontSize: 8.5, color: '#e0f2fe' },
  bandBold: { fontSize: 12, fontWeight: 'bold', color: '#ffffff' },
  stat: { flex: 1, borderRadius: 3, padding: 6, backgroundColor: '#f1f5f9' },
  statNum: { fontSize: 13, fontWeight: 'bold', marginTop: 1 },
  chipOk: { alignSelf: 'flex-end', backgroundColor: '#dcfce7', color: '#166534', padding: '2 6', borderRadius: 8, fontSize: 8, fontWeight: 'bold' },
  chipWarn: { alignSelf: 'flex-end', backgroundColor: '#fef3c7', color: '#92400e', padding: '2 6', borderRadius: 8, fontSize: 8, fontWeight: 'bold' },
  chipBad: { alignSelf: 'flex-end', backgroundColor: '#fee2e2', color: '#991b1b', padding: '2 6', borderRadius: 8, fontSize: 8, fontWeight: 'bold' },
  small: { fontSize: 8, color: '#475569' },
  bold: { fontWeight: 'bold' },
  row: { flexDirection: 'row', gap: 8, marginBottom: 8 },
  box: { flex: 1, border: '0.5pt solid #cbd5e1', borderRadius: 3, padding: 6 },
  label: { fontSize: 7, color: '#64748b', textTransform: 'uppercase', marginBottom: 1 },
  th: { backgroundColor: '#1d5fa6', color: '#ffffff', fontWeight: 'bold', fontSize: 8 },
  tr: { flexDirection: 'row', borderBottom: '0.5pt solid #e2e8f0' },
  td: { padding: 3 },
  sigRow: { flexDirection: 'row', justifyContent: 'space-between', marginTop: 34 },
  sig: { width: '30%', borderTop: '0.5pt solid #0f172a', paddingTop: 3, textAlign: 'center', fontSize: 8 },
  note: { marginTop: 6, padding: 5, backgroundColor: '#fef3c7', fontSize: 8 },
  foot: { position: 'absolute', bottom: 16, left: 28, right: 28, textAlign: 'center', fontSize: 7, color: '#94a3b8' },
})

const dt = (v: string | null | undefined) =>
  v ? new Intl.DateTimeFormat('en-IN', { timeZone: APP_TIME_ZONE, day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: true }).format(new Date(v)) : '-'
const d = (v: string | null | undefined) =>
  v ? new Intl.DateTimeFormat('en-IN', { timeZone: APP_TIME_ZONE, day: '2-digit', month: 'short', year: 'numeric' }).format(new Date(v)) : '-'
const n = (v: number | null | undefined, max = 3) => (v === null || v === undefined ? '-' : new Intl.NumberFormat('en-IN', { maximumFractionDigits: max }).format(v))

function Party({ title, name, lines }: { title: string; name?: string | null; lines: (string | null | undefined)[] }) {
  return (
    <View style={s.box}>
      <Text style={s.label}>{title}</Text>
      <Text style={s.bold}>{name ?? '-'}</Text>
      {lines.filter(Boolean).map((l, i) => <Text key={i}>{l}</Text>)}
    </View>
  )
}
const addr = (p: { address_line1?: string | null; address_line2?: string | null; city?: string | null; district?: string | null; state?: string | null; pincode?: string | null }) =>
  [p.address_line1, p.address_line2, [p.city, p.district].filter(Boolean).join(', '), [p.state, p.pincode].filter(Boolean).join(' - ')].filter(Boolean).join(', ')

const isBlank = (c: string | number | null | undefined) => c === '-' || c === '' || c === 0 || c === '0' || c === null || c === undefined

/**
 * Line table. Columns marked `optional` disappear when every row is empty (for example no batch, expiry or weight on a load),
 * the remaining widths are scaled to fill the page, long codes use a smaller font and an optional totals row closes the table.
 */
function Table({ cols, rows, totals }: { cols: { h: string; w: string; right?: boolean; optional?: boolean; code?: boolean }[]; rows: (string | number)[][]; totals?: (string | number)[] }) {
  const keep = cols.map((c, i) => !c.optional || rows.some((r) => !isBlank(r[i])))
  const shown = cols.map((c, i) => ({ ...c, i })).filter((c) => keep[c.i])
  const total = shown.reduce((sum, c) => sum + parseFloat(c.w), 0)
  const width = (w: string) => `${(parseFloat(w) * 100 / total).toFixed(2)}%`
  return (
    <View style={{ marginTop: 6 }}>
      <View style={[s.tr, s.th]} fixed>{shown.map((c) => <Text key={c.h} style={[s.td, { width: width(c.w), textAlign: c.right ? 'right' : 'left' }]}>{c.h}</Text>)}</View>
      {rows.map((r, ri) => (
        <View key={ri} style={[s.tr, ri % 2 ? { backgroundColor: '#f8fafc' } : {}]} wrap={false}>
          {shown.map((c) => <Text key={c.h} style={[s.td, { width: width(c.w), textAlign: c.right ? 'right' : 'left' }, c.code ? { fontSize: 7 } : {}]}>{isBlank(r[c.i]) && c.optional ? '' : r[c.i]}</Text>)}
        </View>
      ))}
      {totals && (
        <View style={[s.tr, { backgroundColor: '#e2e8f0', fontWeight: 'bold' }]} wrap={false}>
          {shown.map((c) => <Text key={c.h} style={[s.td, { width: width(c.w), textAlign: c.right ? 'right' : 'left', fontWeight: 'bold' }]}>{totals[c.i] ?? ''}</Text>)}
        </View>
      )}
    </View>
  )
}

/** One "Label: value" line that is left out when there is nothing to say. */
function Fact({ label, value, bold }: { label: string; value: string | number | null | undefined; bold?: boolean }) {
  if (value === null || value === undefined || value === '' || value === '-') return null
  return <Text>{label}: <Text style={bold ? s.bold : undefined}>{value}</Text></Text>
}

function PageFooter({ text }: { text: string }) {
  return <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `${text} · Page ${pageNumber} of ${totalPages}`} />
}

function Stat({ label, value, tone }: { label: string; value: string | number; tone?: 'warn' | 'bad' }) {
  return <View style={[s.stat, tone === 'warn' ? { backgroundColor: '#fef3c7' } : tone === 'bad' ? { backgroundColor: '#fee2e2' } : {}]}><Text style={s.label}>{label}</Text><Text style={s.statNum}>{value}</Text></View>
}

const sum = (xs: (number | null | undefined)[]) => xs.reduce<number>((t, x) => t + Number(x ?? 0), 0)

export interface ReceiptPdfData {
  receipt: InwardReceipt
  lines: InwardReceiptLine[]
  warehouse: Warehouse | null
  client: Client | null
  company: Company | null
  gate: GateEntry
}

export function ReceiptPdf({ receipt, lines, warehouse, client, company, gate }: ReceiptPdfData) {
  const issues = lines.filter((l) => l.short_qty > 0 || l.damaged_qty > 0)
  return (
    <Document title={receipt.receipt_no} author={warehouse?.name ?? 'Slott'}>
      <Page size="A4" style={s.page}>
        <View style={s.band}>
          <View>
            <Text style={s.bandTitle}>INWARD RECEIPT (GRN)</Text>
            <Text style={s.bandText}>{warehouse?.name}{warehouse?.code ? ` (${warehouse.code})` : ''}</Text>
            <Text style={s.bandText}>{addr(warehouse ?? {})}{warehouse?.contact_phone ? ` · Phone ${warehouse.contact_phone}` : ''}</Text>
          </View>
          <View style={{ textAlign: 'right' }}>
            <Text style={s.bandBold}>{receipt.receipt_no}</Text>
            <Text style={s.bandText}>Received: {dt(receipt.received_at)}</Text>
            {receipt.status === 'CANCELLED' ? <Text style={[s.chipBad, { marginTop: 3 }]}>CANCELLED</Text> : <Text style={[s.chipOk, { marginTop: 3 }]}>RECEIVED</Text>}
          </View>
        </View>
        <View style={s.row}>
          <Stat label="Items" value={lines.length} />
          <Stat label="Declared" value={n(sum(lines.map((l) => l.declared_qty)))} />
          <Stat label="Accepted" value={n(sum(lines.map((l) => l.accepted_qty)))} />
          <Stat label="Short" value={n(sum(lines.map((l) => l.short_qty)))} tone={sum(lines.map((l) => l.short_qty)) > 0 ? 'warn' : undefined} />
          <Stat label="Damaged" value={n(sum(lines.map((l) => l.damaged_qty)))} tone={sum(lines.map((l) => l.damaged_qty)) > 0 ? 'bad' : undefined} />
          {gate.lorry_temp_c !== null && <Stat label="Arrival temp" value={`${gate.lorry_temp_c} °C`} />}
        </View>

        <View style={s.row}>
          <Party title="Client" name={client?.company_name} lines={[client?.gstin ? `GSTIN: ${client.gstin}` : null, client ? addr(client) : null]} />
          <Party title="From company (sender)" name={company?.name} lines={[company?.gstin ? `GSTIN: ${company.gstin}` : null, company ? addr(company) : null]} />
        </View>

        <View style={s.row}>
          <View style={s.box}>
            <Text style={s.label}>Lorry and driver</Text>
            <Fact label="Lorry" value={`${gate.lorry_number}${gate.lorry_type ? ` (${gate.lorry_type})` : ''}`} bold />
            <Fact label="Driver" value={[gate.driver_name, gate.driver_phone].filter(Boolean).join(' · ')} />
            <Fact label="Licence" value={gate.driver_licence_no} />
            <Fact label="Transporter" value={gate.transporter_name} />
          </View>
          <View style={s.box}>
            <Text style={s.label}>Documents and seal</Text>
            <Fact label="E-way bill" value={gate.eway_bill_number ? `${gate.eway_bill_number}${gate.eway_valid_until ? ` (valid until ${dt(gate.eway_valid_until)})` : ''}` : null} />
            <Fact label="LR no" value={gate.lr_number} />
            <Fact label="Invoice" value={gate.invoice_number} />
            <Fact label="Seal on arrival" value={gate.seal_number_arrival} />
            <Fact label="Arrival temperature" value={gate.lorry_temp_c !== null ? `${gate.lorry_temp_c} °C` : null} />
            <Fact label="Gate pass" value={gate.gate_pass_no} />
            <Fact label="Gate in" value={dt(gate.gate_in_at)} />
          </View>
        </View>

        <Table
          cols={[
            { h: '#', w: '4%' }, { h: 'Item / SKU / Batch', w: '25%' }, { h: 'Expiry', w: '10%', optional: true }, { h: 'Declared', w: '10%', right: true },
            { h: 'Accepted', w: '9%', right: true }, { h: 'Short', w: '7%', right: true, optional: true }, { h: 'Damaged', w: '8%', right: true, optional: true },
            { h: 'Weight kg', w: '9%', right: true, optional: true }, { h: 'Slots', w: '18%', code: true },
          ]}
          rows={lines.map((l) => [
            l.line_no, `${l.item_name}${l.sku ? ` / ${l.sku}` : ''}${l.batch_no ? ` / ${l.batch_no}` : ''}`, l.expiry_date ? d(l.expiry_date) : '',
            `${n(l.declared_qty)} ${l.unit}`, n(l.accepted_qty), n(l.short_qty), n(l.damaged_qty), n(l.weight_kg), l.slot_codes.join(', '),
          ])}
          totals={lines.length > 1 ? ['', 'Total', '', n(sum(lines.map((l) => l.declared_qty))), n(sum(lines.map((l) => l.accepted_qty))), n(sum(lines.map((l) => l.short_qty))), n(sum(lines.map((l) => l.damaged_qty))), n(sum(lines.map((l) => l.weight_kg))), ''] : undefined}
        />

        {issues.length > 0 && (
          <View style={s.note}>
            <Text style={s.bold}>Shortage and damage remarks</Text>
            {issues.map((l) => (
              <Text key={l.id}>
                Line {l.line_no} {l.item_name}: {l.short_qty > 0 ? `short ${n(l.short_qty)} ${l.unit}. ` : ''}{l.damaged_qty > 0 ? `damaged ${n(l.damaged_qty)} ${l.unit}. ` : ''}{l.remarks ?? ''}
              </Text>
            ))}
          </View>
        )}
        {receipt.remarks && <Text style={{ marginTop: 6 }}>Remarks: {receipt.remarks}</Text>}
        {receipt.status === 'CANCELLED' && <Text style={{ marginTop: 6, color: '#dc2626' }}>Cancelled: {receipt.cancel_reason}</Text>}

        <View style={s.sigRow} wrap={false}>
          <Text style={s.sig}>Received by (warehouse)</Text>
          <Text style={s.sig}>Driver</Text>
          <Text style={s.sig}>Client representative</Text>
        </View>
        <PageFooter text={`Computer generated receipt · ${receipt.receipt_no}`} />
      </Page>
    </Document>
  )
}

export interface ChallanPdfData {
  challan: DeliveryChallan
  lines: DeliveryChallanLine[]
  warehouse: Warehouse | null
  client: Client | null
  toCompany: Company | null
  gate: GateEntry | null
  signatureDataUrl: string | null
}

export function ChallanPdf({ challan, lines, warehouse, client, toCompany, gate, signatureDataUrl }: ChallanPdfData) {
  return (
    <Document title={challan.challan_no} author={warehouse?.name ?? 'Slott'}>
      <Page size="A4" style={s.page}>
        <View style={s.band}>
          <View>
            <Text style={s.bandTitle}>DELIVERY CHALLAN</Text>
            <Text style={s.bandText}>{warehouse?.name}{warehouse?.code ? ` (${warehouse.code})` : ''}</Text>
            <Text style={s.bandText}>{addr(warehouse ?? {})}{warehouse?.contact_phone ? ` · Phone ${warehouse.contact_phone}` : ''}</Text>
          </View>
          <View style={{ textAlign: 'right' }}>
            <Text style={s.bandBold}>{challan.challan_no}</Text>
            <Text style={s.bandText}>Dispatched: {dt(challan.dispatched_at)}</Text>
            {challan.status === 'CANCELLED' && <Text style={[s.chipBad, { marginTop: 3 }]}>CANCELLED</Text>}
          </View>
        </View>
        <View style={s.row}>
          <Stat label="Items" value={lines.length} />
          <Stat label="Total quantity" value={n(sum(lines.map((l) => l.quantity)))} />
          <Stat label="Packages" value={n(sum(lines.map((l) => l.packages)), 0)} />
          <Stat label="Weight kg" value={n(sum(lines.map((l) => l.weight_kg)))} />
        </View>

        <View style={s.row}>
          <Party title="From (warehouse and client)" name={client?.company_name} lines={[`Stored at: ${warehouse?.name ?? '-'}`, client?.gstin ? `GSTIN: ${client.gstin}` : null, client ? addr(client) : null]} />
          <Party title="To (receiver company)" name={toCompany?.name} lines={[toCompany?.gstin ? `GSTIN: ${toCompany.gstin}` : null, toCompany ? addr(toCompany) : null]} />
        </View>

        <View style={s.row}>
          <View style={s.box}>
            <Text style={s.label}>Lorry and driver</Text>
            <Fact label="Lorry" value={`${gate?.lorry_number ?? ''}${gate?.lorry_type ? ` (${gate.lorry_type})` : ''}`} bold />
            <Fact label="Driver" value={[gate?.driver_name, gate?.driver_phone].filter(Boolean).join(' · ')} />
            <Fact label="Licence" value={gate?.driver_licence_no} />
            <Fact label="Transporter" value={gate?.transporter_name} />
          </View>
          <View style={s.box}>
            <Text style={s.label}>Dispatch details</Text>
            <Fact label="E-way bill" value={gate?.eway_bill_number ? `${gate.eway_bill_number}${gate.eway_valid_until ? ` (valid until ${dt(gate.eway_valid_until)})` : ''}` : null} />
            <Fact label="Seal number" value={challan.seal_number} />
            <Fact label="Dispatch temperature" value={challan.dispatch_temp_c !== null ? `${challan.dispatch_temp_c} °C` : null} />
            <Fact label="Gate pass" value={gate?.gate_pass_no} />
          </View>
        </View>

        <Table
          cols={[
            { h: '#', w: '4%' }, { h: 'Item / SKU', w: '26%' }, { h: 'Batch', w: '12%', optional: true }, { h: 'Expiry', w: '11%', optional: true },
            { h: 'Quantity', w: '13%', right: true }, { h: 'Packages', w: '9%', right: true, optional: true }, { h: 'Weight kg', w: '10%', right: true, optional: true }, { h: 'Slot', w: '19%', code: true },
          ]}
          rows={lines.map((l) => [l.line_no, `${l.item_name}${l.sku ? ` / ${l.sku}` : ''}`, l.batch_no ?? '', l.expiry_date ? d(l.expiry_date) : '', `${n(l.quantity)} ${l.unit}`, n(l.packages, 0), n(l.weight_kg), l.slot_code])}
          totals={lines.length > 1 ? ['', 'Total', '', '', n(sum(lines.map((l) => l.quantity))), n(sum(lines.map((l) => l.packages)), 0), n(sum(lines.map((l) => l.weight_kg))), ''] : undefined}
        />
        {challan.remarks && <Text style={{ marginTop: 6 }}>Remarks: {challan.remarks}</Text>}
        {challan.status === 'CANCELLED' && <Text style={{ marginTop: 6, color: '#dc2626' }}>Cancelled: {challan.cancel_reason}</Text>}

        <View style={s.sigRow} wrap={false}>
          <Text style={s.sig}>Issued by (warehouse)</Text>
          <Text style={s.sig}>Driver</Text>
          <View style={{ width: '34%', alignItems: 'center' }}>
            {signatureDataUrl ? <Image src={signatureDataUrl} style={{ height: 40, objectFit: 'contain' }} /> : <View style={{ height: 40 }} />}
            <Text style={[s.sig, { width: '100%' }]}>Receiver: {challan.receiver_name ?? ''} {challan.pod_signed_at ? `(${dt(challan.pod_signed_at)})` : ''}</Text>
          </View>
        </View>
        <PageFooter text={`Computer generated challan · ${challan.challan_no}`} />
      </Page>
    </Document>
  )
}


// ------------------------------------------------------------------ Tax invoice (Phase 3) ------------------------------------------------------------------
export interface InvoicePdfData {
  invoice: Invoice
  lines: InvoiceLine[]
  tax: InvoiceTaxLine[]
  terms?: string | null
  /** shown on the draft preview only */
  watermark?: string | null
  /** UPI payment QR (data URL) for the balance, made when the PDF is generated */
  upiQr?: string | null
}

type Snap = Record<string, string | boolean | null | undefined>
const SECTION_TITLE = { RENT: 'A. Rent (storage)', LABOUR: 'B. Labour (handling)', OTHER: 'C. Other charges' } as const
const SUPPLY_LABEL = { INTRA: 'Intra-state supply: CGST + SGST', INTER: 'Inter-state supply: IGST', CONSUMER: 'Unregistered recipient: CGST + SGST' } as const
const money = (p: number) => formatIndian(p)

export function InvoicePdf({ invoice: inv, lines, tax, terms, watermark, upiQr }: InvoicePdfData) {
  const sup = (inv.supplier_snapshot ?? {}) as Snap
  const cli = (inv.client_snapshot ?? {}) as Snap
  const sections = (['RENT', 'LABOUR', 'OTHER'] as const).filter((sec) => lines.some((l) => l.section === sec))
  const hasLorry = lines.some((l) => l.lorry_number)
  const taxBy = (sec: string) => tax.filter((t) => t.section === sec)
  const exempt = tax.filter((t) => t.exempt)
  return (
    <Document title={inv.invoice_no ?? 'Draft invoice'}>
      <Page size="A4" style={s.page}>
        {watermark && <Text style={{ position: 'absolute', top: 300, left: 90, fontSize: 70, color: '#e2e8f0', transform: 'rotate(-30deg)' }}>{watermark}</Text>}
        <View style={s.band}>
          <View style={{ maxWidth: '58%' }}>
            <Text style={s.bandTitle}>TAX INVOICE</Text>
            <Text style={[s.bandBold, { marginTop: 2 }]}>{String(sup.legal_name || sup.name || '')}</Text>
            <Text style={s.bandText}>{String(sup.address ?? '')}</Text>
            <Text style={s.bandText}>GSTIN: {String(sup.gstin || '-')}{sup.pan ? `   PAN: ${String(sup.pan)}` : ''}</Text>
            {sup.state_name ? <Text style={s.bandText}>State: {String(sup.state_name)}{sup.state_code ? ` (${String(sup.state_code)})` : ''}</Text> : null}
          </View>
          <View style={{ textAlign: 'right' }}>
            <Text style={s.bandBold}>{inv.invoice_no ?? 'DRAFT'}</Text>
            <Text style={s.bandText}>Date: {d(inv.invoice_date)}</Text>
            <Text style={s.bandText}>Due: {d(inv.due_date)}</Text>
            <Text style={s.bandText}>Period: {d(inv.period_from)} to {d(inv.period_to)}</Text>
            {inv.irn ? <Text style={s.bandText}>IRN: {inv.irn}</Text> : null}
            <Text style={[inv.status === 'PAID' ? s.chipOk : inv.status === 'OVERDUE' ? s.chipBad : s.chipWarn, { marginTop: 3 }]}>{String(inv.status).replace('_', ' ')}</Text>
          </View>
        </View>
        <View style={s.row}>
          <Party title="Bill to" name={String(cli.name ?? '')} lines={[String(cli.address ?? ''), `GSTIN: ${cli.gstin ? String(cli.gstin) : 'Unregistered'}`, cli.pan ? `PAN: ${String(cli.pan)}` : null]} />
          <Party title="Place of supply" name={`${String(inv.place_of_supply ?? '')}`} lines={[SUPPLY_LABEL[inv.supply_kind as keyof typeof SUPPLY_LABEL] ?? '']} />
        </View>

        {sections.map((sec) => {
          const rows = lines.filter((l) => l.section === sec)
          const taxable = rows.reduce((a, l) => a + l.taxable_paise, 0)
          const cols = sec === 'LABOUR'
            ? [{ h: 'Document', w: '17%' }, ...(hasLorry ? [{ h: 'Lorry', w: '12%' }] : []), { h: 'Description', w: hasLorry ? '27%' : '39%' }, { h: 'Qty', w: '9%', right: true }, { h: 'Rate', w: '11%', right: true }, { h: 'Discount', w: '10%', right: true }, { h: 'Taxable', w: '14%', right: true }]
            : [{ h: 'Description', w: '44%' }, { h: 'SAC', w: '9%' }, { h: 'Qty', w: '10%', right: true }, { h: 'Rate', w: '12%', right: true }, { h: 'Discount', w: '10%', right: true }, { h: 'Taxable', w: '15%', right: true }]
          const body = rows.map((l) => sec === 'LABOUR'
            ? [l.doc_no ?? '-', ...(hasLorry ? [l.lorry_number ?? '-'] : []), l.description, `${n(l.quantity, 3)} ${l.unit}`, money(l.rate_paise), money(l.discount_paise), money(l.taxable_paise)]
            : [`${l.description}${l.from_date ? ` (${d(l.from_date)} to ${d(l.to_date)})` : ''}`, l.sac_code ?? '-', `${n(l.quantity, 3)} ${l.unit}`, money(l.rate_paise), money(l.discount_paise), money(l.taxable_paise)])
          return (
            <View key={sec} style={{ marginBottom: 8 }} wrap>
              <Text style={[s.bold, { marginTop: 4 }]}>{SECTION_TITLE[sec]}</Text>
              <Table cols={cols} rows={body} />
              <Text style={{ textAlign: 'right', marginTop: 2 }} wrap={false}><Text style={s.bold}>Subtotal {SECTION_TITLE[sec].slice(0, 1)}: </Text>{money(taxable)}</Text>
            </View>
          )
        })}

        <Text style={[s.bold, { marginTop: 4 }]}>Tax summary</Text>
        <Table
          cols={[{ h: 'Section', w: '22%' }, { h: 'SAC', w: '12%' }, { h: 'Taxable', w: '18%', right: true }, { h: 'Rate', w: '8%', right: true }, { h: 'CGST', w: '13%', right: true }, { h: 'SGST', w: '13%', right: true }, { h: 'IGST', w: '14%', right: true }]}
          rows={(['RENT', 'LABOUR', 'OTHER'] as const).flatMap((sec) => taxBy(sec).map((t) => [SECTION_TITLE[sec].slice(3), t.sac_code ?? '-', money(t.taxable_paise), bpToPercent(t.gst_rate_bp), money(t.cgst_paise), money(t.sgst_paise), money(t.igst_paise)]))}
        />
        {exempt.length > 0 && <Text style={s.note}>Exempt supply: {exempt.map((t) => t.exempt_reason).filter(Boolean).join('; ') || 'exempt'}</Text>}

        <View style={{ alignSelf: 'flex-end', width: '50%', marginTop: 8 }} wrap={false}>
          {([['Taxable value', inv.taxable_paise], ['CGST', inv.cgst_paise], ['SGST', inv.sgst_paise], ['IGST', inv.igst_paise], ['Round off', inv.round_off_paise]] as [string, number][]).map(([k, v]) => (
            <View key={k} style={{ flexDirection: 'row', justifyContent: 'space-between' }}><Text>{k}</Text><Text>{money(v)}</Text></View>
          ))}
          <View style={{ flexDirection: 'row', justifyContent: 'space-between', borderTop: '1pt solid #0f172a', marginTop: 2, paddingTop: 2 }}>
            <Text style={s.bold}>Grand total (INR)</Text><Text style={s.bold}>{money(inv.grand_total_paise)}</Text>
          </View>
          {(inv.paid_paise > 0 || inv.credit_paise > 0) && (
            <View style={{ marginTop: 4 }}>
              <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}><Text>Paid</Text><Text>- {money(inv.paid_paise)}</Text></View>
              {inv.credit_paise > 0 && <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}><Text>Credit notes</Text><Text>- {money(inv.credit_paise)}</Text></View>}
            </View>
          )}
          <View style={{ flexDirection: 'row', justifyContent: 'space-between', backgroundColor: '#1d5fa6', marginTop: 4, padding: 5, borderRadius: 3 }}>
            <Text style={{ color: '#ffffff', fontWeight: 'bold' }}>Balance due (INR)</Text><Text style={{ color: '#ffffff', fontWeight: 'bold' }}>{money(Math.max(inv.grand_total_paise - inv.paid_paise - inv.credit_paise, 0))}</Text>
          </View>
        </View>
        <Text style={{ marginTop: 6 }}><Text style={s.bold}>Amount in words: </Text>{amountInWords(inv.grand_total_paise)}</Text>

        <View style={[s.row, { marginTop: 10 }]} wrap={false}>
          <View style={s.box}>
            <Text style={s.label}>Bank details</Text>
            <Text>{String(sup.bank_name ?? '')} {String(sup.bank_branch ?? '')}</Text>
            <Text>A/c: {String(sup.bank_account ?? '-')}   IFSC: {String(sup.bank_ifsc ?? '-')}</Text>
            {sup.upi_id ? <Text>UPI: {String(sup.upi_id)}</Text> : null}
            {upiQr ? <View style={{ marginTop: 4, flexDirection: 'row', alignItems: 'center', gap: 6 }}><Image src={upiQr} style={{ width: 58, height: 58 }} /><Text style={s.small}>Scan to pay the balance by UPI</Text></View> : null}
          </View>
          <View style={s.box}>
            <Text style={s.label}>Terms</Text>
            <Text>{terms ?? ''}</Text>
          </View>
        </View>
        <Text style={{ marginTop: 8, textAlign: 'center', color: '#1d5fa6', fontWeight: 'bold' }}>Thank you for your business.</Text>
        <View style={s.sigRow} wrap={false}>
          <Text style={s.sig}>Receiver's signature</Text>
          <Text style={s.sig}>For {String(sup.legal_name || sup.name || 'the supplier')}{'\n'}Authorised signatory</Text>
        </View>
        <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `${inv.invoice_no ?? 'DRAFT'} · page ${pageNumber} of ${totalPages} · computer generated invoice`} />
      </Page>
    </Document>
  )
}


// ------------------------------------------------------------------ Cold chain (Phase 4) ------------------------------------------------------------------
const fnum = (v: number | null | undefined, max = 1) => (v === null || v === undefined ? '-' : new Intl.NumberFormat('en-IN', { maximumFractionDigits: max }).format(v))
const mins = (m: number) => (m >= 60 ? `${Math.floor(m / 60)} h ${Math.round(m % 60)} min` : `${Math.round(m)} min`)

/** Readings chart drawn as SVG: the allowed range as a shaded band, the line broken wherever data is missing. */
function ReadingsChart({ rows, lo, hi, width = 520, height = 150 }: { rows: { t: number; v: number }[]; lo: number | null; hi: number | null; width?: number; height?: number }) {
  if (rows.length < 2) return <Text style={s.small}>Not enough readings to draw a chart.</Text>
  const vs = rows.map((r) => r.v)
  const min = Math.min(...vs, lo ?? Infinity), max = Math.max(...vs, hi ?? -Infinity)
  const y = (v: number) => (max === min ? height / 2 : height - ((v - min) / (max - min)) * height)
  return (
    <View>
      <Svg width={width} height={height + 4} viewBox={`0 0 ${width} ${height + 4}`}>
        <Rect x={0} y={0} width={width} height={height} fill="#f8fafc" />
        {lo !== null && hi !== null && <Rect x={0} y={y(hi)} width={width} height={Math.max(y(lo) - y(hi), 1)} fill="#d1fae5" />}
        <Path d={sparkPath(rows, width, height, 15 * 60_000, lo ?? undefined, hi ?? undefined)} stroke="#1d5fa6" strokeWidth={1.2} fill="none" />
      </Svg>
      <Text style={s.small}>Range {fnum(min)} to {fnum(max)} C{lo !== null && hi !== null ? `; allowed ${fnum(lo)} to ${fnum(hi)} C (green band)` : ''}. A gap in the line means no data was received.</Text>
    </View>
  )
}

export interface ClientTempReportPdfData {
  client: Client
  from: string; to: string; generatedAt: string
  periods: { zone_code: string; zone_name: string; temp_min: number | null; temp_max: number | null; slots: string[]; brigades: number; from_date: string; to_date: string; min_c: number | null; max_c: number | null; avg_c: number | null; readings: number; minutes_out: number; minutes_covered: number; minutes_period: number; approx: boolean }[]
  lorry: { doc_type: string; doc_no: string; at: string; lorry_number: string | null; temp_c: number | null }[]
}
export function ClientTempReportPdf({ client, from, to, generatedAt, periods, lorry }: ClientTempReportPdfData) {
  return (
    <Document title={`Temperature report ${client.company_name}`}>
      <Page size="A4" style={s.page}>
        <View style={s.head}><View><Text style={s.title}>TEMPERATURE COMPLIANCE REPORT</Text><Text style={s.bold}>{client.company_name}</Text><Text>{client.gstin ? `GSTIN ${client.gstin}` : ''}</Text></View>
          <View style={{ textAlign: 'right' }}><Text>Period: {d(from)} to {d(to)}</Text><Text>Generated: {dt(generatedAt)}</Text></View></View>
        <Text style={s.small}>Only the places and days your stock was stored are included. Out of range is measured against the zone limits with no tolerance; minutes are the time between readings (gaps over 15 minutes are not counted as covered).</Text>
        <Text style={[s.bold, { marginTop: 8 }]}>Storage zones and temperatures</Text>
        <Table cols={[{ h: 'Zone', w: '17%' }, { h: 'Allowed', w: '11%' }, { h: 'Your stock there', w: '19%' }, { h: 'Min', w: '7%', right: true }, { h: 'Max', w: '7%', right: true }, { h: 'Avg', w: '7%', right: true }, { h: 'Out of range', w: '12%', right: true }, { h: 'Coverage', w: '12%', right: true }, { h: 'Readings', w: '8%', right: true }]}
          rows={periods.map((p) => [`${p.zone_code} ${p.zone_name}`, p.temp_min !== null && p.temp_max !== null ? `${fnum(p.temp_min, 0)} to ${fnum(p.temp_max, 0)} C` : '-', `${d(p.from_date)} to ${d(p.to_date)}\n${p.brigades} Pallet(s): ${p.slots.join(', ')}`,
            fnum(p.min_c), fnum(p.max_c), fnum(p.avg_c), mins(p.minutes_out), `${p.minutes_period > 0 ? Math.round((p.minutes_covered / p.minutes_period) * 100) : 0}%`, `${p.readings}${p.approx ? '*' : ''}`])} />
        {periods.some((p) => p.approx) && <Text style={s.small}>* includes hourly summaries of older data: out-of-range time for those hours is counted per hour.</Text>}
        {periods.length === 0 && <Text style={s.note}>No stock of this client was stored in any zone during this period.</Text>}
        <Text style={[s.bold, { marginTop: 10 }]}>Lorry temperatures at arrival and dispatch</Text>
        <Table cols={[{ h: 'Document', w: '26%' }, { h: 'Type', w: '20%' }, { h: 'Date and time', w: '26%' }, { h: 'Lorry', w: '16%' }, { h: 'Temp C', w: '12%', right: true }]}
          rows={lorry.map((l) => [l.doc_no, l.doc_type === 'INWARD_RECEIPT' ? 'Arrival' : 'Dispatch', dt(l.at), l.lorry_number ?? '-', fnum(l.temp_c)])} />
        <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `${client.company_name} · temperature report · page ${pageNumber} of ${totalPages}`} />
      </Page>
    </Document>
  )
}

export interface EvidencePackPdfData {
  alert: Alert; zone: Zone | null; warehouse: Warehouse | null; sensor: Sensor | null
  evidence: { recorded_at: string; value: number; raw_value: number; source: string }[]
  stock: AlertStock[]; notices: ClientNotice[]; clientNames: Record<string, string>; photos?: string[]; generatedAt?: string
}
export function EvidencePackPdf({ alert: a, zone, warehouse, sensor, evidence, stock, notices, clientNames, photos = [], generatedAt }: EvidencePackPdfData) {
  const rows = evidence.map((e) => ({ t: Date.parse(e.recorded_at), v: e.value }))
  const timeline: [string | null, string][] = [[a.event_start, 'Event start (first reading out of range)'], [a.opened_at, 'Alert opened'], [a.escalation_level > 0 ? a.escalated_at : null, `Sent up (L${a.escalation_level})`],
    [a.acknowledged_at, 'Seen'], [a.recovered_at, 'Readings back in range'], [a.resolved_at, 'Resolved']]
  const shown = evidence.length > 360 ? evidence.filter((_, i) => i % Math.ceil(evidence.length / 360) === 0) : evidence
  return (
    <Document title={`Proof pack ${a.id.slice(0, 8)}`}>
      <Page size="A4" style={s.page}>
        <View style={s.head}><View><Text style={s.title}>TEMP ALERT: PROOF PACK</Text><Text style={s.bold}>{warehouse?.name ?? ''} · zone {zone?.code ?? ''} {zone?.name ?? ''}</Text></View>
          <View style={{ textAlign: 'right' }}><Text>Alert {a.id.slice(0, 8)}</Text><Text>Generated {dt(generatedAt ?? new Date().toISOString())}</Text></View></View>
        <View style={s.row}>
          <Party title="Event" name={`${a.kind.replace('_', ' ')} · ${a.severity}`} lines={[`Started ${dt(a.event_start)}`, a.recovered_at ? `Recovered ${dt(a.recovered_at)}` : 'Still in progress', `Duration ${mins(a.duration_min)}`]} />
          <Party title="Measurements" name={`Peak ${fnum(a.peak_value)} C`} lines={[`Deviation beyond limit ${fnum(a.peak_deviation)} C`, `Limit ${fnum(a.limit_value)} C; allowed ${zone ? `${fnum(zone.temp_min, 0)} to ${fnum(zone.temp_max, 0)} C` : '-'}`, `Sensor ${sensor?.name ?? '-'} (${sensor?.serial_no ?? '-'})`]} />
        </View>
        <Text style={s.bold}>Readings chart</Text>
        <ReadingsChart rows={rows} lo={zone?.temp_min ?? null} hi={zone?.temp_max ?? null} />
        <Text style={[s.bold, { marginTop: 8 }]}>Timeline</Text>
        {timeline.filter(([ts]) => ts).map(([ts, label]) => <Text key={label}>{dt(ts)}  -  {label}</Text>)}
        {a.status === 'RESOLVED' && <View style={s.note}><Text style={s.bold}>Cause</Text><Text>{a.cause}</Text><Text style={s.bold}>Action taken</Text><Text>{a.action_taken}</Text><Text>Resolved {dt(a.resolved_at)}</Text></View>}
        <Text style={[s.bold, { marginTop: 8 }]}>Affected stock (clients, batches, Pallets)</Text>
        <Table cols={[{ h: 'Client', w: '28%' }, { h: 'Slot', w: '12%' }, { h: 'Item', w: '24%' }, { h: 'Batch', w: '18%' }, { h: 'Qty', w: '18%', right: true }]}
          rows={stock.map((x) => [x.client_name, x.slot_code ?? '-', x.item_name ?? '-', x.batch_no ?? '-', x.quantity !== null ? `${fnum(x.quantity, 3)} ${x.unit ?? ''}` : '-'])} />
        {notices.length > 0 && <><Text style={[s.bold, { marginTop: 8 }]}>Client notices</Text>
          {notices.map((n) => <Text key={n.id}>{clientNames[n.client_id] ?? n.client_id}: {n.status}{n.approved_at ? ` (${dt(n.approved_at)})` : ''}</Text>)}</>}
        <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `Evidence pack ${a.id.slice(0, 8)} · page ${pageNumber} of ${totalPages}`} />
      </Page>
      <Page size="A4" style={s.page}>
        <Text style={s.bold}>Evidence readings ({evidence.length} raw readings from 30 minutes before the event{evidence.length > shown.length ? `; every ${Math.ceil(evidence.length / 360)}th shown` : ''})</Text>
        <Table cols={[{ h: 'Time (IST)', w: '40%' }, { h: 'Value C', w: '20%', right: true }, { h: 'Raw C', w: '20%', right: true }, { h: 'Source', w: '20%' }]}
          rows={shown.map((e) => [dt(e.recorded_at), fnum(e.value, 2), fnum(e.raw_value, 2), e.source])} />
        {photos.length > 0 && <><Text style={[s.bold, { marginTop: 8 }]}>Photos</Text><View style={{ flexDirection: 'row', flexWrap: 'wrap', gap: 6 }}>{photos.map((p, i) => <Image key={i} src={p} style={{ width: 160, height: 120 }} />)}</View></>}
        <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `Evidence pack ${a.id.slice(0, 8)} · page ${pageNumber} of ${totalPages}`} />
      </Page>
    </Document>
  )
}

export interface RegisterPdfData { title: string; subtitle?: string; columns: { h: string; w: string; right?: boolean }[]; rows: (string | number)[][]; signature?: boolean; generatedAt?: string }
/** One generic register: the daily log sheet (with a signature line), the calibration register and the alert register. */
export function RegisterPdf({ title, subtitle, columns, rows, signature, generatedAt }: RegisterPdfData) {
  return (
    <Document title={title}>
      <Page size="A4" style={s.page} orientation="landscape">
        <View style={s.head}><View><Text style={s.title}>{title}</Text>{subtitle && <Text style={s.bold}>{subtitle}</Text>}</View><View style={{ textAlign: 'right' }}><Text>Generated {dt(generatedAt ?? new Date().toISOString())}</Text></View></View>
        <Table cols={columns} rows={rows} />
        {rows.length === 0 && <Text style={s.note}>No entries.</Text>}
        {signature && <View style={s.sigRow} wrap={false}><Text style={s.sig}>Checked by (name and signature)</Text><Text style={s.sig}>Supervisor</Text><Text style={s.sig}>Date</Text></View>}
        <Text style={s.foot} fixed render={({ pageNumber, totalPages }) => `${title} · page ${pageNumber} of ${totalPages}`} />
      </Page>
    </Document>
  )
}
