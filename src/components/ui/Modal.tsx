import { X } from 'lucide-react'
import { useEffect, useId, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'

export interface ModalProps {
  open: boolean
  title: string
  onClose: () => void
  children: ReactNode
  footer?: ReactNode
  size?: 'md' | 'lg'
}

export function Modal({ open, title, onClose, children, footer, size = 'md' }: ModalProps) {
  const { t } = useTranslation()
  const titleId = useId()

  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && onClose()
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [open, onClose])

  if (!open) return null
  return (
    <div className="fixed inset-0 z-50 flex items-end justify-center bg-[#17191F]/30 backdrop-blur-xs sm:items-center sm:p-4" onMouseDown={onClose}>
      <div
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        onMouseDown={(e) => e.stopPropagation()}
        className={`flex max-h-[92vh] w-full flex-col rounded-t-[20px] border border-[#E5E7EB] bg-white shadow-[var(--shadow-float)] sm:rounded-[20px] ${size === 'lg' ? 'sm:max-w-3xl' : 'sm:max-w-lg'}`}
      >
        <div className="flex items-center justify-between border-b border-[#E5E7EB] px-6 py-4">
          <h2 id={titleId} className="text-lg font-bold text-[#17191F]">{title}</h2>
          <button onClick={onClose} className="rounded-full p-1.5 text-[#78879A] transition-colors hover:bg-[#F7F8FA] hover:text-[#17191F]" aria-label={t('common.close')}>
            <X className="h-5 w-5" />
          </button>
        </div>
        <div className="overflow-y-auto px-6 py-5">{children}</div>
        {footer && <div className="flex justify-end gap-2.5 border-t border-[#E5E7EB] px-6 py-3.5">{footer}</div>}
      </div>
    </div>
  )
}

export function ConfirmDialog({
  open,
  title,
  message,
  confirmLabel,
  danger,
  loading,
  onConfirm,
  onClose,
}: {
  open: boolean
  title: string
  message: string
  confirmLabel?: string
  danger?: boolean
  loading?: boolean
  onConfirm: () => void
  onClose: () => void
}) {
  const { t } = useTranslation()
  return (
    <Modal
      open={open}
      title={title}
      onClose={onClose}
      footer={
        <>
          <button className="rounded-full border border-[#E5E7EB] bg-white px-4 py-2 text-sm font-medium text-[#17191F] transition-colors hover:bg-[#F7F8FA]" onClick={onClose}>
            {t('common.cancel')}
          </button>
          <button
            disabled={loading}
            className={`rounded-full px-5 py-2 text-sm font-semibold text-white transition-all ${danger ? 'bg-red-600 hover:bg-red-700' : 'bg-[#FF315F] shadow-[var(--shadow-pink)] hover:bg-[#E6224F]'} disabled:opacity-60`}
            onClick={onConfirm}
          >
            {confirmLabel ?? t('common.confirm')}
          </button>
        </>
      }
    >
      <p className="text-sm text-[#78879A]">{message}</p>
    </Modal>
  )
}
