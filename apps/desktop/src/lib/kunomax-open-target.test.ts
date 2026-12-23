import { describe, expect, it } from 'vitest'

import {
  normalizeKunomaxOpenString,
  pathFromKunomaxDeepLink,
  pathFromOpenDeepLink,
  resolveKunomaxOpenPath
} from './kunomax-open-target'

describe('normalizeKunomaxOpenString', () => {
  it('accepts hash-router paths and strips a leading hash', () => {
    expect(normalizeKunomaxOpenString('/index-network/intent/1')).toBe('/index-network/intent/1')
    expect(normalizeKunomaxOpenString('#/index-network/intent/1')).toBe('/index-network/intent/1')
  })

  it('maps plugin-scoped kunomax:// deep links to the same path', () => {
    expect(normalizeKunomaxOpenString('kunomax://index-network/intent/1')).toBe('/index-network/intent/1')
    expect(normalizeKunomaxOpenString('kunomax://index-network/intent/1?focus=true')).toBe(
      '/index-network/intent/1?focus=true'
    )
  })

  it('maps kunomax://open/… deep links by stripping the open host', () => {
    expect(normalizeKunomaxOpenString('kunomax://open/index-network/intent/1')).toBe('/index-network/intent/1')
    expect(normalizeKunomaxOpenString('kunomax://open/settings/plugins')).toBe('/settings/plugins')
  })

  it('rejects reserved kunomax kinds and unsafe paths', () => {
    expect(normalizeKunomaxOpenString('kunomax://blueprint/morning-brief')).toBeNull()
    expect(normalizeKunomaxOpenString('kunomax://plugin/install')).toBeNull()
    expect(normalizeKunomaxOpenString('https://example.com/x')).toBeNull()
    expect(normalizeKunomaxOpenString('/../etc/passwd')).toBeNull()
    expect(normalizeKunomaxOpenString('index-network')).toBeNull()
  })
})

describe('resolveKunomaxOpenPath', () => {
  it('merges structured path + params', () => {
    expect(resolveKunomaxOpenPath({ path: '/index-network/intent/1', params: { focus: 'true' } })).toBe(
      '/index-network/intent/1?focus=true'
    )
  })

  it('resolves href the same as a bare string', () => {
    expect(resolveKunomaxOpenPath({ href: 'kunomax://index-network/intent/1' })).toBe('/index-network/intent/1')
  })
})

describe('pathFromKunomaxDeepLink', () => {
  it('builds the navigate path from a plugin-scoped deep-link payload', () => {
    expect(pathFromKunomaxDeepLink('index-network', 'intent/1')).toBe('/index-network/intent/1')
  })

  it('builds the navigate path from kunomax://open/… payloads', () => {
    expect(pathFromOpenDeepLink('index-network/intent/1')).toBe('/index-network/intent/1')
    expect(pathFromKunomaxDeepLink('open', 'agent/42')).toBe('/agent/42')
  })

  it('ignores reserved kinds', () => {
    expect(pathFromKunomaxDeepLink('blueprint', 'morning-brief')).toBeNull()
    expect(pathFromKunomaxDeepLink('plugin', 'install')).toBeNull()
  })
})
