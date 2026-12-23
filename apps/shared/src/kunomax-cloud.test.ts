import { describe, expect, it } from 'vitest'

import { isKunomaxCloudUrl } from './kunomax-cloud'

describe('isKunomaxCloudUrl', () => {
  it('recognises production and staging agent hosts, nothing else', () => {
    expect(isKunomaxCloudUrl('https://ares-3009.agents.kunomaxagent.com')).toBe(true)
    expect(isKunomaxCloudUrl('https://ares--app.agents.staging-nousresearch.com/')).toBe(true)
    expect(isKunomaxCloudUrl('https://agents.kunomaxagent.com.evil.example')).toBe(false)
    expect(isKunomaxCloudUrl('https://my-box.tailnet.ts.net')).toBe(false)
    expect(isKunomaxCloudUrl('not a url')).toBe(false)
    expect(isKunomaxCloudUrl(undefined)).toBe(false)
  })
})
