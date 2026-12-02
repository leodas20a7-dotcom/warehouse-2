import { zodResolver } from '@hookform/resolvers/zod'
import { useMutation } from '@tanstack/react-query'
import { Wand2 } from 'lucide-react'
import { useForm } from 'react-hook-form'
import { useTranslation } from 'react-i18next'
import { toast } from 'sonner'
import { useAuth } from '../../auth/AuthProvider'
import { creatableRoles } from '../../auth/roles'
import { Button } from '../../components/ui/Button'
import { Field, Input, Select } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { errorMessage } from '../../lib/errors'
import { supabase } from '../../lib/supabase'
import { createUserSchema, generateTempPassword, type CreateUserInput, type CreateUserOutput } from './schema'

export function CreateUserDialog({
  initial,
  applicantId,
  title,
  onClose,
  onCreated,
}: {
  initial?: Partial<CreateUserInput>
  applicantId?: string
  title: string
  onClose: () => void
  onCreated: () => void
}) {
  const { t } = useTranslation()
  const { profile } = useAuth()
  const roles = creatableRoles(profile?.role)

  const { register, handleSubmit, setValue, formState: { errors } } = useForm<CreateUserInput, unknown, CreateUserOutput>({
    resolver: zodResolver(createUserSchema),
    defaultValues: {
      full_name: '',
      email: '',
      phone: '',
      role: 'ACCOUNTANT',
      password: generateTempPassword(),
      warehouse_ids: [],
      ...initial,
    },
  })

  const create = useMutation({
    mutationFn: async (v: CreateUserOutput) => {
      // Runs server-side with the service key; the browser only sends its own JWT.
      const { error } = await supabase.functions.invoke('create-user', {
        body: { ...v, applicant_id: applicantId ?? null },
      })
      if (error) throw error
    },
    onSuccess: () => {
      toast.success(t('users.created'))
      onCreated()
    },
    onError: async (e) => toast.error(await errorMessage(e)),
  })

  return (
    <Modal
      open
      title={title}
      onClose={onClose}
      footer={
        <>
          <Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
          <Button type="submit" form="create-user-form" loading={create.isPending}>{t('common.create')}</Button>
        </>
      }
    >
      <form id="create-user-form" onSubmit={handleSubmit((v) => create.mutate(v))} className="grid gap-4 sm:grid-cols-2" noValidate>
        <Field label={t('users.fullName')} htmlFor="cu-name" error={errors.full_name?.message} className="sm:col-span-2">
          <Input id="cu-name" {...register('full_name')} />
        </Field>
        <Field label={t('common.email')} htmlFor="cu-email" error={errors.email?.message}>
          <Input id="cu-email" type="email" autoComplete="off" {...register('email')} />
        </Field>
        <Field label={t('common.phone')} htmlFor="cu-phone" optional error={errors.phone?.message}>
          <Input id="cu-phone" type="tel" {...register('phone')} />
        </Field>
        <Field label={t('common.role')} htmlFor="cu-role" error={errors.role?.message}>
          <Select id="cu-role" {...register('role')}>
            {roles.map((r) => <option key={r} value={r}>{t(`roles.${r}`)}</option>)}
          </Select>
        </Field>
        <Field label={t('users.password')} htmlFor="cu-pass" hint={t('users.tempPasswordHelp')} error={errors.password?.message}>
          <div className="flex gap-2">
            <Input id="cu-pass" autoComplete="new-password" className="font-mono" {...register('password')} />
            <Button variant="secondary" size="sm" aria-label="Generate" onClick={() => setValue('password', generateTempPassword())} icon={<Wand2 className="h-4 w-4" />} />
          </div>
        </Field>
        <div className="sm:col-span-2">
          <p className="rounded-xl bg-[#F7F8FA] p-3 text-sm text-[#78879A]">{t('users.accountantHelp')}</p>
        </div>
      </form>
    </Modal>
  )
}
