import { z } from 'zod'
import { optionalText, requiredText } from '../../lib/zod'
import type { TablesInsert, Warehouse } from '../../lib/types'

export const warehouseSchema = z.object({
  code: z
    .string()
    .trim()
    .transform((v) => v.toUpperCase())
    .refine((v) => v === '' || /^[A-Z0-9]{1,10}$/.test(v), 'validation.code'),
  name: requiredText(150),
  address_line1: optionalText(200),
  city: optionalText(100),
  state: requiredText(100),
})

export type WarehouseFormInput = z.input<typeof warehouseSchema>
export type WarehouseFormOutput = z.output<typeof warehouseSchema>

export const emptyWarehouse: WarehouseFormInput = {
  code: '',
  name: '',
  address_line1: '',
  city: '',
  state: 'Tamil Nadu',
}

const str = (v: unknown) => (v === null || v === undefined ? '' : String(v))

export function toFormValues(w: Warehouse): WarehouseFormInput {
  return {
    code: w.code,
    name: w.name,
    address_line1: str(w.address_line1),
    city: str(w.city),
    state: w.state,
  }
}

/** Build the insert/update payload; an empty code lets the database generate W<n>. */
export function toPayload(v: WarehouseFormOutput): TablesInsert<'warehouses'> {
  const { code, ...rest } = v
  return code ? { ...rest, code } : rest
}
