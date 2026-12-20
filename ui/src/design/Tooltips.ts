import { useEffect } from 'react'

// A single tip for the workspace and all modal sheets. Use the top layer so
// the tip can clear the edges of a scroll viewer and the sheet itself.
export function useTooltips() {
  useEffect(() => {
    const tip = document.createElement('div')
    tip.setAttribute('role', 'tooltip')
    tip.className = 'acrylic'
    tip.popover = 'manual'
    let timer = 0
    let anchor: HTMLElement | null = null
    function close() {
      clearTimeout(timer)
      tip.remove()
      anchor = null
    }
    function enter(e: Event) {
      if (!(e.target instanceof Element)) return
      const target = e.target.closest<HTMLElement>('[data-tip]')
      if (!target || target === anchor || (e.type === 'focusin' && !target.matches(':focus-visible'))) return
      if (e instanceof PointerEvent && (e.buttons || e.pointerType === 'touch')) return
      close()
      anchor = target
      timer = window.setTimeout(() => {
        if (!target.isConnected || !target.dataset.tip || !target.getClientRects().length) return
        tip.textContent = target.dataset.tip
        const parent = target.closest('dialog') ?? document.body
        parent.append(tip)
        tip.showPopover()
        const rect = target.getBoundingClientRect()
        const x = rect.left + (rect.width - tip.offsetWidth) / 2
        const above = rect.top - tip.offsetHeight - 8
        tip.style.left = Math.max(8, Math.min(x, innerWidth - tip.offsetWidth - 8)) + 'px'
        tip.style.top = (above < 8 ? rect.bottom + 8 : above) + 'px'
      }, 550)
    }
    function leave(e: PointerEvent) {
      if (anchor && !anchor.contains(e.relatedTarget as Node | null)) close()
    }
    const controller = new AbortController()
    const { signal } = controller
    document.addEventListener('pointerover', enter, { signal })
    document.addEventListener('pointerout', leave, { signal })
    document.addEventListener('focusin', enter, { signal })
    for (const event of ['focusout', 'pointerdown', 'keydown', 'scroll'])
      document.addEventListener(event, close, { signal, capture: true })
    window.addEventListener('blur', close, { signal })
    window.addEventListener('resize', close, { signal })
    return () => {
      close()
      controller.abort()
    }
  }, [])
}
