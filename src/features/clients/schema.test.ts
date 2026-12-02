import { describe, expect, it } from 'vitest'
import { clientSchema, companySchema, contractSchema, emptyClient, emptyCompany, emptyContract } from './schema'

const issues = (r: { success: boolean; error?: { issues: { path: PropertyKey[]; message: string }[] } }) =>
  r.success ? [] : (r.error?.issues ?? []).map((i) => `${String(i.path[0])}:${i.message}`)

describe('client form', () => {
  it('accepts a minimal client', () => {
    const r = clientSchema.parse({ ...emptyClient, company_name: 'Sri Foods' })
    expect(r.company_name).toBe('Sri Foods')
    expect(r.gstin).toBeNull()
    expect(r.status).toBe('ACTIVE')
  })
  it('validates GSTIN format and checksum', () => {
    expect(issues(clientSchema.safeParse({ ...emptyClient, company_name: 'X', gstin: '33AABCT1332L1ZL' }))).toEqual([])
    expect(issues(clientSchema.safeParse({ ...emptyClient, company_name: 'X', gstin: '33AABCT1332L1ZZ' }))).toEqual(['gstin:validation.gstin'])
    expect(issues(clientSchema.safeParse({ ...emptyClient, company_name: 'X', gstin: '123' }))).toEqual(['gstin:validation.gstin'])
  })
  it('upper-cases GSTIN', () => {
    const r = clientSchema.parse({ ...emptyClient, company_name: 'X', gstin: '33aabct1332l1zl' })
    expect(r.gstin).toBe('33AABCT1332L1ZL')
  })
  it('validates email and phone', () => {
    const bad = clientSchema.safeParse({ ...emptyClient, company_name: 'X', email: 'nope', phone: 'abc' })
    expect(issues(bad).sort()).toEqual(['email:validation.email', 'phone:validation.phone'])
  })
})

describe('company and contract forms', () => {
  it('validates a company GSTIN', () => {
    expect(issues(companySchema.safeParse({ ...emptyCompany, name: 'Receiver Mart', gstin: '27AAPFU0939F1ZV' }))).toEqual([])
    expect(issues(companySchema.safeParse({ ...emptyCompany, name: 'Receiver Mart', gstin: '27AAPFU0939F1ZX' }))).toEqual(['gstin:validation.gstin'])
  })
  it('parses a contract with deposit in paise and a default notice period', () => {
    const r = contractSchema.parse({ ...emptyContract('w1'), security_deposit_paise: '50000', notice_period_days: '' })
    expect(r.security_deposit_paise).toBe(0)
    expect(r.notice_period_days).toBe(30)
  })
  it('rejects an end date before the start date and a missing warehouse', () => {
    expect(issues(contractSchema.safeParse({ ...emptyContract('w1'), start_date: '2027-01-10', end_date: '2027-01-01' }))).toEqual(['end_date:validation.endBeforeStart'])
    expect(issues(contractSchema.safeParse(emptyContract('')))).toEqual(['warehouse_id:validation.required'])
  })
})
