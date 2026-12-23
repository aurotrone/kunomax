// The Kunomax home the desktop main process runs against, resolved once at boot.
// Resolving it here also registers it with the file-preview read guard, so the
// home's (and every profile's) credential stores are refused before any IPC
// read can be served.

import { resolveDesktopKunomaxHome } from './data-paths'
import { directoryExists } from './fs-probes'
import { setSensitiveKunomaxHome } from './hardening'
import { readWindowsUserEnvVar } from './windows-user-env'

export function resolveMainKunomaxHome(home: string): string {
  const kunomaxHome = resolveDesktopKunomaxHome({
    home,
    directoryExists,
    readWindowsHome: (): string | null => readWindowsUserEnvVar('KUNOMAX_HOME')
  })

  setSensitiveKunomaxHome(kunomaxHome)

  return kunomaxHome
}
