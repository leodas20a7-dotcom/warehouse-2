import { describe, expect, it } from 'vitest'
import { emptyWarehouse, toPayload, warehouseSchema } from './schema'

describe('warehouseSchema', () => {
  it('maps blanks to null and lets the DB generate the code', () => {
    const out = warehouseSchema.parse({ ...emptyWarehouse, name: 'Chennai Cold Hub' })
    const payload = toPayload(out)
    expect(payload).not.toHaveProperty('code')
    expect(payload).toMatchObject({ name: 'Chennai Cold Hub', state: 'Tamil Nadu' })
  })
  it('uppercases the code', () => {
    const r = warehouseSchema.safeParse({ ...emptyWarehouse, name: 'X', code: 'w9' })
    expect(r.success && r.data).toMatchObject({ code: 'W9' })
  })
})
