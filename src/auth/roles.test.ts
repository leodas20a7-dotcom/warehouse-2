import { describe, expect, it } from 'vitest'
import { canAccess, canDecide, canOperate, canWrite, creatableRoles, navFor } from './roles'

describe('role access map', () => {
  it('gives the admin every page', () => {
    expect(navFor('SUPER_ADMIN').map((n) => n.area)).toEqual([
      'dashboard', 'warehouses', 'zones', 'slots', 'clients', 'gate', 'receipts',
      'stock', 'dispatch', 'challans', 'users',
      'invoices', 'ledger', 'rates', 'billingSettings',
      'advice',
    ])
  })
  it('gives a client only its own portal pages', () => {
    expect(navFor('CLIENT').map((n) => n.area)).toEqual(['portal', 'receipts', 'stock', 'dispatch', 'challans', 'invoices', 'ledger', 'advice', 'notices'])
    for (const area of ['dashboard', 'warehouses', 'zones', 'slots', 'clients', 'gate', 'users', 'rates', 'billingSettings'] as const)
      expect(canAccess('CLIENT', area)).toBe(false)
  })
  it('gives anonymous users nothing', () => {
    expect(navFor(null)).toEqual([])
    expect(canAccess(undefined, 'dashboard')).toBe(false)
  })
  it('limits approvals, cancellations and adjustments to admins', () => {
    expect(canDecide('SUPER_ADMIN')).toBe(true)
    expect(canDecide('CLIENT')).toBe(false)
    expect(canOperate('SUPER_ADMIN')).toBe(true)
    expect(canOperate('CLIENT')).toBe(false)
  })
  it('limits who can create which users', () => {
    expect(creatableRoles('SUPER_ADMIN')).toEqual(['ACCOUNTANT'])
    expect(creatableRoles('ACCOUNTANT')).toEqual([])
    expect(creatableRoles('CLIENT')).toEqual([])
  })
  it('only lets admins edit warehouses', () => {
    expect(canWrite('SUPER_ADMIN', 'warehouses')).toBe(true)
    expect(canWrite('ACCOUNTANT', 'warehouses')).toBe(false)
  })
  it('lets an accountant read and export billing but change nothing', () => {
    for (const area of ['invoices', 'ledger', 'rates', 'billingSettings', 'clients'] as const) {
      expect(canAccess('ACCOUNTANT', area)).toBe(true)
      expect(canWrite('ACCOUNTANT', area)).toBe(false)
    }
    for (const area of ['gate', 'stock', 'dispatch', 'users'] as const) expect(canAccess('ACCOUNTANT', area)).toBe(false)
    expect(canDecide('ACCOUNTANT')).toBe(false)
    expect(canOperate('ACCOUNTANT')).toBe(false)
  })
  it('keeps rate cards and invoice issuing admin-only', () => {
    expect(canWrite('SUPER_ADMIN', 'rates')).toBe(true)
    expect(canWrite('SUPER_ADMIN', 'invoices')).toBe(true)
    for (const role of ['ACCOUNTANT', 'CLIENT'] as const) {
      expect(canWrite(role, 'rates')).toBe(false)
      expect(canWrite(role, 'invoices')).toBe(false)
    }
  })
  it('keeps client notices client-only', () => {
    expect(canAccess('CLIENT', 'notices')).toBe(true)
    expect(canAccess('ACCOUNTANT', 'notices')).toBe(false)
  })
})
