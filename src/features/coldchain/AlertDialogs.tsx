import { useMutation, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import { toast } from 'sonner'
import { Button } from '../../components/ui/Button'
import { Field, Textarea } from '../../components/ui/Field'
import { Modal } from '../../components/ui/Modal'
import { errorMessage } from '../../lib/errors'
import { supabase } from '../../lib/supabase'
import type { Alert } from '../../lib/types'

export const refreshAlerts = (qc: ReturnType<typeof useQueryClient>) => { for (const k of ['alerts', 'cc_overview', 'alert_detail', 'maintenance']) void qc.invalidateQueries({ queryKey: [k] }) }

export function useAcknowledge() {
  const { t } = useTranslation()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (id: string) => { const { error } = await supabase.rpc('acknowledge_alert', { p_alert_id: id }); if (error) throw error },
    onSuccess: () => { toast.success(t('cold.acknowledged')); refreshAlerts(qc) },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
}

/** Resolve: cause and action taken are optional (default to 'Resolved'). */
export function ResolveDialog({ alert, onClose }: { alert: Alert; onClose: () => void }) {
  const { t } = useTranslation()
  const qc = useQueryClient()
  const [cause, setCause] = useState('')
  const [action, setAction] = useState('')
  const save = useMutation({
    mutationFn: async () => {
      const { error } = await supabase.rpc('resolve_alert', {
        p_alert_id: alert.id,
        p_cause: cause.trim() || 'Resolved',
        p_action: action.trim() || 'Resolved',
      })
      if (error) throw error
    },
    onSuccess: () => { toast.success(t('cold.resolved')); refreshAlerts(qc); onClose() },
    onError: async (e) => toast.error(await errorMessage(e)),
  })
  return (
    <Modal open title={t('cold.resolveTitle')} onClose={onClose} footer={<><Button variant="secondary" onClick={onClose}>{t('common.cancel')}</Button>
      <Button loading={save.isPending} onClick={() => save.mutate()}>{t('cold.resolve')}</Button></>}>
      <div className="space-y-3 text-sm">
        <Field label={t('cold.cause')} htmlFor="rs-cause" optional><Textarea id="rs-cause" value={cause} onChange={(e) => setCause(e.target.value)} /></Field>
        <Field label={t('cold.actionTaken')} htmlFor="rs-action" optional><Textarea id="rs-action" value={action} onChange={(e) => setAction(e.target.value)} /></Field>
      </div>
    </Modal>
  )
}
