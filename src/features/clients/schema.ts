import { passwordProblem } from '../../lib/password'
import { z } from 'zod'
import { isValidGstin } from '../../lib/gstin'
import { optionalEmail, optionalPhone, requiredText } from '../../lib/zod'
import { Constants, type Client, type Company, type Contract } from '../../lib/types'

const gstinField = z
  .string()
  .trim()
  .transform((v) => v.toUpperCase())
  .refine((v) => v === '' || isValidGstin(v), 'validation.gstin')
  .transform((v) => (v === '' ? null : v))

export const clientSchema = z
  .object({
    company_name: requiredText(200),
    gstin: gstinField,
    phone: optionalPhone,
    email: optionalEmail,
    status: z.enum(['ACTIVE', 'INACTIVE'] as const),
    login_password: z.string().optional().transform((v) => (v ?? '').trim()),
  })
  .superRefine((v, ctx) => {
    if (!v.login_password) return
    if (!v.email) ctx.addIssue({ code: 'custom', path: ['email'], message: 'validation.required' })
    const problem = passwordProblem(v.login_password)
    if (problem) ctx.addIssue({ code: 'custom', path: ['login_password'], message: problem })
  })

export type ClientFormInput = z.input<typeof clientSchema>
export type ClientFormOutput = z.output<typeof clientSchema>

export const emptyClient: ClientFormInput = {
  company_name: '', gstin: '', phone: '', email: '', status: 'ACTIVE', login_password: '',
}

const str = (v: unknown) => (v === null || v === undefined ? '' : String(v))

export function clientToForm(c: Client): ClientFormInput {
  return {
    company_name: c.company_name, gstin: str(c.gstin), phone: str(c.phone), email: str(c.email),
    status: c.status === 'ON_HOLD' ? 'INACTIVE' : c.status as 'ACTIVE' | 'INACTIVE',
    login_password: '',
  }
}

// ---------- company master (sender / receiver) ----------
export const companySchema = z
  .object({
    name: requiredText(200),
    kind: z.enum(Constants.public.Enums.company_kind),
    gstin: gstinField,
  })
export type CompanyFormInput = z.input<typeof companySchema>
export type CompanyFormOutput = z.output<typeof companySchema>
export const emptyCompany: CompanyFormInput = {
  name: '', kind: 'BOTH', gstin: '',
}
export function companyToForm(c: Company): CompanyFormInput {
  return {
    name: c.name, kind: c.kind, gstin: str(c.gstin),
  }
}

// ---------- contract ----------
export const contractSchema = z
  .object({
    warehouse_id: z.string().min(1, 'validation.required'),
    contract_no: z.string().trim().transform((v) => (v === '' ? null : v)),
    start_date: z.string().min(1, 'validation.required'),
    end_date: z.string().transform((v) => (v === '' ? null : v)),
    min_days: z.string().trim().refine((v) => v === '' || /^\d+$/.test(v), 'validation.positiveInt').transform((v) => (v === '' ? 0 : Number(v))),
    committed_brigades: z.string().trim().refine((v) => v === '' || /^\d+$/.test(v), 'validation.positiveInt').transform((v) => (v === '' ? 0 : Number(v))),
    security_deposit_paise: z.string().trim().transform(() => 0),
    notice_period_days: z.string().trim().refine((v) => v === '' || /^\d+$/.test(v), 'validation.positiveInt').transform((v) => (v === '' ? 30 : Number(v))),
    status: z.enum(Constants.public.Enums.contract_status),
  })
  .refine((v) => !v.end_date || v.end_date >= v.start_date, { path: ['end_date'], message: 'validation.endBeforeStart' })
export type ContractFormInput = z.input<typeof contractSchema>
export type ContractFormOutput = z.output<typeof contractSchema>
export const emptyContract = (warehouseId = ''): ContractFormInput => ({
  warehouse_id: warehouseId, contract_no: '', start_date: new Date().toISOString().slice(0, 10), end_date: '',
  min_days: '', committed_brigades: '', security_deposit_paise: '', notice_period_days: '30', status: 'ACTIVE',
})
export function contractToForm(c: Contract): ContractFormInput {
  return {
    warehouse_id: c.warehouse_id, contract_no: str(c.contract_no), start_date: c.start_date, end_date: str(c.end_date),
    min_days: String(c.min_days), committed_brigades: String(c.committed_brigades),
    security_deposit_paise: '0', notice_period_days: String(c.notice_period_days),
    status: c.status,
  }
}
