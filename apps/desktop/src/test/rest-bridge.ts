import { vi } from 'vitest'

import type { KunomaxApiRequest } from '@/global'

/** Install a fake `window.kunomaxDesktop.api`, the preload bridge every REST helper sends through. */
export function installRestBridge(answer: (request: KunomaxApiRequest) => object) {
  const api = vi.fn(async (request: KunomaxApiRequest) => answer(request))

  Object.defineProperty(window, 'kunomaxDesktop', { configurable: true, value: { api }, writable: true })

  return api
}
