import { zodResolver } from '@hookform/resolvers/zod'
import { useForm } from 'react-hook-form'
import { useTranslation } from 'react-i18next'
import { Button } from '../../components/ui/Button'
import { Field, Input } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { warehouseSchema, type WarehouseFormInput, type WarehouseFormOutput } from './schema'

export function WarehouseForm({
  open,
  title,
  initial,
  saving,
  onClose,
  onSubmit,
}: {
  open: boolean
  title: string
  initial: WarehouseFormInput
  saving: boolean
  onClose: () => void
  onSubmit: (v: WarehouseFormOutput) => void
}) {
  const { t } = useTranslation()
  const { register, handleSubmit, formState: { errors } } = useForm<WarehouseFormInput, unknown, WarehouseFormOutput>({
    resolver: zodResolver(warehouseSchema),
    values: initial,
  })

  return (
    <Modal
      open={open}
      title={title}
      onClose={onClose}
      footer={
        <>
          <Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
          <Button type="submit" form="warehouse-form" loading={saving}>{t('common.save')}</Button>
        </>
      }
    >
      <form id="warehouse-form" onSubmit={handleSubmit(onSubmit)} className="space-y-5" noValidate>
        <Field label={t('warehouses.name')} htmlFor="wh-name" error={errors.name?.message}>
          <Input id="wh-name" {...register('name')} />
        </Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t('warehouses.address1')} htmlFor="wh-address_line1" optional error={errors.address_line1?.message}>
            <Input id="wh-address_line1" {...register('address_line1')} />
          </Field>
          <Field label={t('warehouses.city')} htmlFor="wh-city" optional error={errors.city?.message}>
            <Input id="wh-city" {...register('city')} />
          </Field>
          <Field label={t('warehouses.state')} htmlFor="wh-state" error={errors.state?.message}>
            <Input id="wh-state" {...register('state')} />
          </Field>
        </div>
      </form>
    </Modal>
  )
}
