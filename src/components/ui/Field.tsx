import clsx from 'clsx'
import { Check, ChevronDown, Search } from 'lucide-react'
import { Children, forwardRef, isValidElement, useEffect, useId, useLayoutEffect, useRef, useState, type CSSProperties, type InputHTMLAttributes, type KeyboardEvent, type ReactElement, type ReactNode, type SelectHTMLAttributes, type TextareaHTMLAttributes } from 'react'
import { createPortal } from 'react-dom'
import { useTranslation } from 'react-i18next'

const control =
  'block w-full rounded-xl border border-[#E5E7EB] bg-white px-3.5 py-2.5 text-sm text-[#17191F] shadow-[var(--shadow-card)] placeholder:text-[#78879A]/70 transition-colors focus:border-[#FF315F] focus:outline-none focus:ring-2 focus:ring-[#FF315F]/15 disabled:bg-[#F7F8FA] disabled:text-[#78879A] aria-[invalid=true]:border-red-500'

export interface FieldProps {
  label: string
  htmlFor: string
  error?: string
  hint?: string
  optional?: boolean
  className?: string
  children: ReactNode
}

/** Label + control + translated validation message. Zod messages are i18n keys. */
export function Field({ label, htmlFor, error, hint, optional, className, children }: FieldProps) {
  const { t } = useTranslation()
  return (
    <div className={clsx('space-y-1.5', className)}>
      <label htmlFor={htmlFor} className="block text-sm font-semibold text-[#17191F]">
        {label}
        {optional && <span className="ml-1 font-normal text-[#78879A]">({t('common.optional')})</span>}
      </label>
      {children}
      {error ? (
        <p className="text-xs text-red-600" role="alert" id={`${htmlFor}-error`}>
          {t(error, { defaultValue: error, max: 20000 })}
        </p>
      ) : hint ? (
        <p className="text-xs text-[#78879A]">{hint}</p>
      ) : null}
    </div>
  )
}

export const Input = forwardRef<HTMLInputElement, InputHTMLAttributes<HTMLInputElement>>(function Input(
  { className, ...props },
  ref,
) {
  return <input ref={ref} className={clsx(control, className)} {...props} />
})

interface Opt { value: string; label: string; disabled: boolean }

/** Flattens <option> children (also inside fragments and arrays) into plain data. */
function optionsOf(children: ReactNode): Opt[] {
  const out: Opt[] = []
  const walk = (nodes: ReactNode) => {
    Children.forEach(nodes, (c) => {
      if (!isValidElement(c)) return
      const el = c as ReactElement<{ value?: string | number; children?: ReactNode; disabled?: boolean }>
      if (el.type === 'option') out.push({ value: String(el.props.value ?? ''), label: textOf(el.props.children), disabled: !!el.props.disabled })
      else if (el.props?.children) walk(el.props.children)
    })
  }
  walk(children)
  return out
}
const textOf = (n: ReactNode): string => (typeof n === 'string' || typeof n === 'number' ? String(n) : Array.isArray(n) ? n.map(textOf).join('') : isValidElement(n) ? textOf((n as ReactElement<{ children?: ReactNode }>).props.children) : '')

/** More than this many choices and the list gets a search box. */
const SEARCH_ABOVE = 6

/**
 * A normal select for short lists. With many choices (clients, warehouses...) it becomes a search box with suggestions:
 * type part of a name or code and the list narrows. The real <select> stays in the page (hidden), so forms, validation and tests behave as before.
 */
export const Select = forwardRef<HTMLSelectElement, SelectHTMLAttributes<HTMLSelectElement>>(function Select(
  { className, children, ...props },
  ref,
) {
  const { t } = useTranslation()
  const inner = useRef<HTMLSelectElement | null>(null)
  const setRefs = (el: HTMLSelectElement | null) => { inner.current = el; if (typeof ref === 'function') ref(el); else if (ref) (ref as { current: HTMLSelectElement | null }).current = el }
  const opts = optionsOf(children)
  // clients, warehouses, companies and the like always get the search box (the lists keep growing); other lists only when long
  const entity = /client|warehouse|company|compan|zone|slot|vacancy|user|customer/i.test(`${props.id ?? ''} ${props.name ?? ''} ${props['aria-label'] ?? ''}`)
  const count = opts.filter((o) => o.value !== '').length
  const searchable = count > 1 && (entity || count > SEARCH_ABOVE)
  const [open, setOpen] = useState(false)
  const [q, setQ] = useState('')
  const [active, setActive] = useState(0)
  const [label, setLabel] = useState('')
  const root = useRef<HTMLDivElement | null>(null)
  const triggerRef = useRef<HTMLButtonElement | null>(null)
  const menuRef = useRef<HTMLDivElement | null>(null)
  const [menuStyle, setMenuStyle] = useState<CSSProperties | null>(null)
  const listId = useId()

  // keep the shown text in step with the real select (react-hook-form sets its value without events)
  useEffect(() => {
    const el = inner.current
    const text = el ? (el.selectedOptions[0]?.text ?? '') : ''
    if (text !== label) setLabel(text)
  })
  useLayoutEffect(() => {
    if (!open) { setMenuStyle(null); return }
    const updatePos = () => {
      const btn = triggerRef.current
      if (!btn) return
      const r = btn.getBoundingClientRect()
      const width = Math.max(r.width, 192)
      const left = Math.max(8, Math.min(r.left, window.innerWidth - width - 8))
      const spaceBelow = window.innerHeight - r.bottom
      const openUp = spaceBelow < 220 && r.top > spaceBelow
      setMenuStyle(
        openUp
          ? { position: 'fixed', left, width, bottom: window.innerHeight - r.top + 6, zIndex: 9999 }
          : { position: 'fixed', left, width, top: r.bottom + 6, zIndex: 9999 },
      )
    }
    updatePos()
    const onScroll = (e: Event) => {
      if (menuRef.current && menuRef.current.contains(e.target as Node)) return
      updatePos()
    }
    window.addEventListener('resize', updatePos)
    window.addEventListener('scroll', onScroll, true)
    return () => {
      window.removeEventListener('resize', updatePos)
      window.removeEventListener('scroll', onScroll, true)
    }
  }, [open])
  useEffect(() => {
    if (!open) return
    const close = (e: MouseEvent) => {
      const target = e.target as Node
      if (root.current?.contains(target) || menuRef.current?.contains(target)) return
      setOpen(false)
    }
    document.addEventListener('mousedown', close)
    return () => document.removeEventListener('mousedown', close)
  }, [open])

  const shown = opts.filter((o) => o.value !== '' && (!searchable || q.trim() === '' || q.toLowerCase().split(/\s+/).filter(Boolean).every((w) => o.label.toLowerCase().includes(w))))
  const placeholder = opts.find((o) => o.value === '')?.label || t('common.select')
  const choose = (o: Opt) => {
    const el = inner.current
    if (el) { el.value = o.value; el.dispatchEvent(new Event('change', { bubbles: true })) }
    setLabel(o.label); setOpen(false); setQ('')
  }
  const clear = () => { const el = inner.current; if (el) { el.value = ''; el.dispatchEvent(new Event('change', { bubbles: true })) } setLabel(placeholder); setOpen(false); setQ('') }
  const hasEmpty = opts.some((o) => o.value === '')
  const onKey = (e: KeyboardEvent<HTMLElement>) => {
    if (!open) {
      if (e.key === 'ArrowDown' || e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpen(true); setActive(0) }
      return
    }
    if (e.key === 'ArrowDown') { e.preventDefault(); setActive((a) => Math.min(a + 1, shown.length - 1)) }
    else if (e.key === 'ArrowUp') { e.preventDefault(); setActive((a) => Math.max(a - 1, 0)) }
    else if (e.key === 'Enter') { e.preventDefault(); if (shown[active]) choose(shown[active]) }
    else if (e.key === 'Escape') { e.preventDefault(); setOpen(false) }
  }
  const isPlaceholder = !label || (hasEmpty && label === placeholder && (!inner.current || inner.current.value === ''))
  return (
    <div ref={root} className="relative">
      <select ref={setRefs} className="sr-only" tabIndex={-1} aria-hidden {...props}>{children}</select>
      <button
        ref={triggerRef}
        type="button"
        id={props.id}
        disabled={props.disabled}
        aria-invalid={props['aria-invalid']}
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={listId}
        onKeyDown={!searchable ? onKey : undefined}
        className={clsx(
          control,
          'flex items-center justify-between gap-2 pr-3 text-left',
          open && 'border-[#FF315F] ring-2 ring-[#FF315F]/15',
          isPlaceholder ? 'text-[#78879A]' : 'font-medium text-[#17191F]',
          className,
        )}
        onClick={() => { setOpen(!open); setActive(0) }}
      >
        <span className="truncate">{label || placeholder}</span>
        <ChevronDown className={clsx('h-4 w-4 shrink-0 text-[#78879A] transition-transform duration-150', open && 'rotate-180 text-[#FF315F]')} aria-hidden />
      </button>
      {open && menuStyle && createPortal(
        <div
          ref={menuRef}
          style={menuStyle}
          onMouseDown={(e) => e.stopPropagation()}
          className="overflow-hidden rounded-2xl border border-[#E5E7EB] bg-white p-1.5 shadow-[var(--shadow-float)]"
        >
          {searchable && (
            <div className="mb-1 flex items-center gap-2 rounded-xl bg-[#F7F8FA] px-3 py-2">
              <Search className="h-4 w-4 shrink-0 text-[#78879A]" aria-hidden />
              <input
                autoFocus
                role="combobox"
                aria-expanded
                aria-controls={listId}
                aria-label={t('common.search')}
                placeholder={t('common.search')}
                value={q}
                onChange={(e) => { setQ(e.target.value); setActive(0) }}
                onKeyDown={onKey}
                className="w-full bg-transparent text-sm text-[#17191F] outline-none placeholder:text-[#78879A]"
              />
            </div>
          )}
          <ul id={listId} role="listbox" className="max-h-60 space-y-0.5 overflow-y-auto text-sm">
            {hasEmpty && q === '' && (
              <li role="option" aria-selected={isPlaceholder}>
                <button
                  type="button"
                  className={clsx(
                    'flex w-full items-center justify-between gap-2 rounded-xl px-3 py-2 text-left transition-colors',
                    isPlaceholder ? 'bg-[#F7F8FA] font-medium text-[#17191F]' : 'text-[#78879A] hover:bg-[#F7F8FA]',
                  )}
                  onClick={clear}
                >
                  <span className="truncate">{placeholder}</span>
                  {isPlaceholder && <Check className="h-4 w-4 shrink-0 text-[#FF315F]" aria-hidden />}
                </button>
              </li>
            )}
            {shown.map((o, i) => {
              const selected = !isPlaceholder && o.label === label
              return (
                <li key={o.value} role="option" aria-selected={selected}>
                  <button
                    type="button"
                    disabled={o.disabled}
                    onMouseEnter={() => setActive(i)}
                    onClick={() => choose(o)}
                    className={clsx(
                      'flex w-full items-center justify-between gap-2 rounded-xl px-3 py-2 text-left transition-colors',
                      selected
                        ? 'bg-[#FFF0F4] font-semibold text-[#FF315F]'
                        : i === active
                          ? 'bg-[#F7F8FA] text-[#17191F]'
                          : 'text-[#17191F] hover:bg-[#F7F8FA]',
                      o.disabled && 'cursor-not-allowed opacity-50',
                    )}
                  >
                    <span className="truncate">{o.label}</span>
                    {selected && <Check className="h-4 w-4 shrink-0 text-[#FF315F]" aria-hidden />}
                  </button>
                </li>
              )
            })}
            {shown.length === 0 && (
              <li className="px-3 py-3 text-center text-xs text-[#78879A]">{t('common.noMatches')}</li>
            )}
          </ul>
        </div>,
        document.body,
      )}
    </div>
  )
})

export const Textarea = forwardRef<HTMLTextAreaElement, TextareaHTMLAttributes<HTMLTextAreaElement>>(
  function Textarea({ className, ...props }, ref) {
    return <textarea ref={ref} rows={3} className={clsx(control, className)} {...props} />
  },
)

export function Checkbox({ label, ...props }: InputHTMLAttributes<HTMLInputElement> & { label: string }) {
  return (
    <label className="inline-flex cursor-pointer items-center gap-2 text-sm text-slate-700">
      <input type="checkbox" className="h-4 w-4 rounded border-slate-300 text-brand-700 focus:ring-brand-600" {...props} />
      {label}
    </label>
  )
}
