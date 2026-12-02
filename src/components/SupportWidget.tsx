import { LifeBuoy, Mail, MessageCircle, Phone, X } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { useAuth } from '../auth/AuthProvider'
import { canAccess } from '../auth/roles'

export function SupportWidget() {
  const [open, setOpen] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)
  const { profile } = useAuth()

  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false)
    }
    const onClickOutside = (e: MouseEvent) => {
      if (rootRef.current && !rootRef.current.contains(e.target as Node)) setOpen(false)
    }
    document.addEventListener('keydown', onKey)
    document.addEventListener('mousedown', onClickOutside)
    return () => {
      document.removeEventListener('keydown', onKey)
      document.removeEventListener('mousedown', onClickOutside)
    }
  }, [open])

  const role = profile?.role
  const quickLinks = [
    role && canAccess(role, 'gate') ? { to: '/gate', label: 'Gate & Inward' } : null,
    role && canAccess(role, 'dispatch') ? { to: '/dispatch', label: 'Dispatch' } : null,
    role && canAccess(role, 'stock') ? { to: '/stock', label: 'Stock' } : null,
    role && canAccess(role, 'invoices') ? { to: '/invoices', label: 'Invoices' } : null,
  ].filter((x): x is { to: string; label: string } => x !== null)

  return (
    <div ref={rootRef} className="no-print fixed bottom-22 right-4 z-40 lg:bottom-6 lg:right-6">
      {open && (
        <div
          role="dialog"
          aria-label="Customer support"
          className="mb-3 w-80 rounded-[20px] border border-[#E5E7EB] bg-white p-5 shadow-[var(--shadow-float)]"
        >
          <div className="mb-3 flex items-center justify-between">
            <span className="inline-flex items-center gap-1.5 rounded-full bg-[#FFF0F4] px-2.5 py-1 text-xs font-semibold text-[#FF315F]">
              <LifeBuoy className="h-3.5 w-3.5" />
              Support Desk
            </span>
            <button
              type="button"
              onClick={() => setOpen(false)}
              className="rounded-full p-1 text-[#78879A] transition-colors hover:bg-[#F7F8FA] hover:text-[#17191F]"
              aria-label="Close support"
            >
              <X className="h-4 w-4" />
            </button>
          </div>
          <h3 className="text-base font-bold text-[#17191F]">Need help with operations?</h3>
          <p className="mt-1 text-xs leading-relaxed text-[#78879A]">
            Quick shortcuts and direct contact for gate entries, stock, dispatches, or billing.
          </p>

          {quickLinks.length > 0 && (
            <div className="mt-3.5 flex flex-wrap gap-1.5">
              {quickLinks.map((link) => (
                <Link
                  key={link.to}
                  to={link.to}
                  onClick={() => setOpen(false)}
                  className="rounded-full border border-[#E5E7EB] bg-[#F7F8FA] px-3 py-1 text-xs font-medium text-[#17191F] transition-colors hover:border-[#FF315F]/40 hover:bg-[#FFF0F4] hover:text-[#FF315F]"
                >
                  {link.label}
                </Link>
              ))}
            </div>
          )}

          <div className="mt-4 space-y-2 border-t border-[#E5E7EB] pt-3.5 text-xs">
            <a
              href="mailto:support@wareos.app"
              className="flex items-center gap-2.5 rounded-xl px-2.5 py-2 text-[#17191F] transition-colors hover:bg-[#F7F8FA]"
            >
              <Mail className="h-4 w-4 text-[#FF315F]" />
              <span>support@wareos.app</span>
            </a>
            <a
              href="tel:+919000000000"
              className="flex items-center gap-2.5 rounded-xl px-2.5 py-2 text-[#17191F] transition-colors hover:bg-[#F7F8FA]"
            >
              <Phone className="h-4 w-4 text-[#FF315F]" />
              <span>+91 90000 00000 (Ops Desk)</span>
            </a>
          </div>
        </div>
      )}

      <button
        type="button"
        onClick={() => setOpen((v) => !v)}
        aria-expanded={open}
        aria-label="Customer support"
        className="group inline-flex items-center gap-2.5 rounded-full border border-[#E5E7EB] bg-white px-4 py-2.5 text-sm font-semibold text-[#17191F] shadow-[var(--shadow-float)] transition-all duration-200 hover:-translate-y-0.5 hover:border-[#FF315F]/40 hover:shadow-[var(--shadow-pink)]"
      >
        <span className="flex h-7 w-7 items-center justify-center rounded-full bg-[#FF315F] text-white shadow-[var(--shadow-pink)] transition-transform duration-200 group-hover:scale-105">
          <MessageCircle className="h-4 w-4" />
        </span>
        <span className="hidden sm:inline">Support</span>
      </button>
    </div>
  )
}
