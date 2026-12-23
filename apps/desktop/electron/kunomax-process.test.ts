import { describe, expect, it } from 'vitest'

import { commandLineIsKunomaxRuntime } from './kunomax-process'

// HX003: process identity comes from a whole argv TOKEN, never an argv substring.
describe('commandLineIsKunomaxRuntime (HX003 token matching)', () => {
  it('matches a real Kunomax gateway command line', () => {
    expect(commandLineIsKunomaxRuntime('kunomax\0gateway\0run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('kunomax gateway run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('kunomax --profile work gateway run')).toBe(true)
  })

  it('matches a Kunomax launched by an interpreter (basename of a path token)', () => {
    expect(commandLineIsKunomaxRuntime('/venv/bin/python\0/venv/bin/kunomax\0gateway\0run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('C:\\Kunomax\\kunomax.exe gateway run')).toBe(true)
  })

  // The bug this replaces: a bare `.includes('kunomax')` matched any of these.
  it('does NOT match an unrelated process whose path merely contains "kunomax"', () => {
    expect(commandLineIsKunomaxRuntime('vim /home/user/kunomax-notes.txt')).toBe(false)
    expect(commandLineIsKunomaxRuntime('/opt/kunomaxbrew/bin/tool --run')).toBe(false)
    expect(commandLineIsKunomaxRuntime('node /srv/kunomax-dashboard/server.js')).toBe(false)
    expect(commandLineIsKunomaxRuntime('cat ~/.kunomax/config.yaml')).toBe(false)
  })

  // G2 (#150283): the real unmanaged-gateway launch is `python -m kunomax_cli.main … gateway
  // run`, which the executable-basename-only matcher REJECTED — so findRunningGatewayProfiles
  // missed a live gateway at first launch / profile repair. Mirror the canonical Python matcher
  // (gateway.status.looks_like_gateway_command_line): recognize the module entry point, by argv
  // TOKENS not a substring, carrying the gateway subcommand.
  it('matches a module-launched gateway (python -m kunomax_cli.main … gateway run)', () => {
    expect(commandLineIsKunomaxRuntime('python\0-m\0kunomax_cli.main\0-p\0x\0gateway\0run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('python -m kunomax_cli.main -p x gateway run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('/venv/bin/python /venv/lib/kunomax_cli/main.py gateway run')).toBe(true)
    expect(commandLineIsKunomaxRuntime('python -m kunomax_cli.main --profile work gateway run')).toBe(true)
  })

  it('does NOT match a module entry without the gateway subcommand, nor an unrelated kunomax-tool path', () => {
    // A kunomax_cli.main invocation that is not a gateway (e.g. `chat`) is not a running gateway.
    expect(commandLineIsKunomaxRuntime('python -m kunomax_cli.main chat')).toBe(false)
    // HX003: no substring; an unrelated tool whose path contains "kunomax" is never a runtime.
    expect(commandLineIsKunomaxRuntime('/opt/kunomax-tool/foo gateway run')).toBe(false)
    // `-p gateway` is a profile value, not a subcommand.
    expect(commandLineIsKunomaxRuntime('python -m kunomax_cli.main -p gateway chat')).toBe(false)
  })
})
