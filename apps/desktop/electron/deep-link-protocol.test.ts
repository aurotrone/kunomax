import assert from 'node:assert/strict'

import { test } from 'vitest'

import { handleLaunchDeepLink, registerDeepLinkProtocol } from './deep-link-protocol'

function run(env: NodeJS.ProcessEnv, defaultApp = true) {
  const calls: unknown[][] = []
  const log: string[] = []
  registerDeepLinkProtocol({
    app: { setAsDefaultProtocolClient: (...args: unknown[]) => { calls.push(args);

 return true } },
    protocol: 'kunomax',
    env,
    defaultApp,
    argv: ['/electron', '.'],
    execPath: '/electron',
    resolve: entry => `/checkout/${entry}`,
    log: line => log.push(line)
  })

  return { calls, log }
}

test('the E2E/dev guard leaves the OS kunomax:// handler untouched; normal launches still register', () => {
  const skipped = run({ KUNOMAX_DESKTOP_SKIP_PROTOCOL_REGISTRATION: '1' })
  assert.deepEqual(skipped.calls, [])
  assert.match(skipped.log.join('\n'), /registration skipped/)

  assert.deepEqual(run({}).calls, [['kunomax', '/electron', ['/checkout/.']]])
  assert.deepEqual(run({}, false).calls, [['kunomax']])
})

function launch(url: string, ready = true) {
  let activated = 0
  const handled = handleLaunchDeepLink(url, ['kunomax-dev', 'kunomax'], { ready, activate: () => { activated += 1 } })

  return { handled, activated }
}

test('kunomax://launch only focuses the app, whatever it carries, malformed tails included', () => {
  for (const url of ['kunomax://launch', 'kunomax://launch/', 'kunomax://launch/chat/new?prompt=rm%20-rf', 'kunomax://launch/%', 'kunomax-dev://launch?x=1']) {
    assert.deepEqual(launch(url), { handled: true, activated: 1 }, url)
  }

  // A window still booting reveals itself; the link is consumed without an early show.
  assert.deepEqual(launch('kunomax://launch', false), { handled: true, activated: 0 })

  for (const url of ['kunomax://', 'kunomax://open/launch', 'kunomax://plugin/install?repo=launch', 'kunomax://launcher', 'kunomax://close-preview', 'other://launch', 'not a url']) {
    assert.deepEqual(launch(url), { handled: false, activated: 0 }, url)
  }
})
