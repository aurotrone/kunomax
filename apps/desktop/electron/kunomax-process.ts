import { execSync } from 'node:child_process'
import fs from 'node:fs'

/**
 * The Kunomax runtime executable, matched as a whole argv TOKEN's basename — never an
 * argv substring (root AGENTS.md HX003 forbids argv-substring process identity). A
 * substring check over the full command line matched any process whose path merely
 * contained "kunomax" (`vim ~/kunomax-notes.txt`, a `/opt/kunomaxbrew/...` tool), so a
 * recycled PID could be mistaken for a live gateway. Mirrors the whole-token basename
 * policy in `isSharedRuntime` (package-process-reap.ts) and the Python canonical
 * matchers named in AGENTS.md HX003.
 */
const KUNOMAX_RUNTIME_BASENAME = /^kunomax(?:-agent|-acp)?(?:\.exe|\.cmd)?$/i

/** Tokenize a raw command line: `/proc/<pid>/cmdline` is NUL-separated, `ps -o args=`
 *  is whitespace-separated. Either way, split on both so one matcher serves both. */
function commandLineTokens(raw: string): string[] {
  return raw
    .split(/[\0\s]+/)
    .filter(token => token.length > 0)
}

/** The basename of an argv token, `/`- and `\`-separated. */
function tokenBasename(token: string): string {
  return token.replace(/^.*[\\/]/, '')
}

/** True when the tokens carry a `gateway` subcommand (ignoring a `--profile`/`-p VALUE`
 *  pair, whose value could itself be the word `gateway`). Mirrors the canonical matcher's
 *  profile-flag stripping (`gateway.status._gateway_command_subcommand`). */
function tokensNameGatewaySubcommand(tokens: string[]): boolean {
  const filtered: string[] = []
  let skipNext = false

  for (const token of tokens) {
    const lower = token.toLowerCase()

    if (skipNext) {
      skipNext = false
    } else if (lower === '--profile' || lower === '-p') {
      skipNext = true
    } else if (!lower.startsWith('--profile=') && !lower.startsWith('-p=')) {
      filtered.push(lower)
    }
  }

  return filtered.includes('gateway')
}

/** True when `raw` is a Kunomax runtime command line, identified by a whole argv TOKEN
 *  (never an argv substring — root AGENTS.md HX003). Two shapes, mirroring the canonical
 *  Python matcher `gateway.status.looks_like_gateway_command_line`:
 *    1. a token whose basename is the Kunomax executable (`kunomax`, launched directly or by
 *       an interpreter such as `python …/kunomax gateway run`); or
 *    2. a `kunomax_cli.main` / `kunomax_cli/main.py` module entry (`python -m kunomax_cli.main
 *       … gateway run`, the real unmanaged-gateway launch) carrying the `gateway` subcommand.
 *  Shape 2 was missing, so `findRunningGatewayProfiles` could not see a module-launched
 *  gateway at first launch / profile repair. Exported for unit tests. */
export function commandLineIsKunomaxRuntime(raw: string): boolean {
  const tokens = commandLineTokens(raw)

  if (tokens.some(token => KUNOMAX_RUNTIME_BASENAME.test(tokenBasename(token)))) {
    return true
  }

  const hasModuleEntry = tokens.some(token => {
    const lower = token.toLowerCase()

    return lower === 'kunomax_cli.main' || lower === 'kunomax_cli/main.py' || lower.endsWith('/kunomax_cli/main.py')
  })

  return hasModuleEntry && tokensNameGatewaySubcommand(tokens)
}

// True when the given pid belongs to a running Kunomax process, identified by a whole
// argv token (not a substring), avoiding false positives from stale gateway.pid files
// whose PID was recycled by the OS to an unrelated process.
export function isKunomaxProcess(pid: number): boolean {
  try {
    process.kill(pid, 0) // signal 0 = existence check, no signal sent
  } catch {
    return false
  }

  // On macOS / Linux, check the command line to avoid PID recycling false positives.
  try {
    const cmdline = fs.readFileSync(`/proc/${pid}/cmdline`, 'utf8')

    return commandLineIsKunomaxRuntime(cmdline)
  } catch {
    // /proc not available (macOS) — fall back to ps. Use -o args= to inspect
    // the full command line, not just the process name.  -o comm= would return
    // "python3" for any Python process, creating false positives.
    try {
      const out = execSync(`ps -p ${pid} -o args=`, { encoding: 'utf8', timeout: 2000 })

      return commandLineIsKunomaxRuntime(out)
    } catch {
      return false
    }
  }
}
