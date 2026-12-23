/**
 * Kunomax Cloud agents: their public host is `<label>.agents.kunomaxagent.com`
 * (staging `<label>.agents.staging-nousresearch.com`), the URL the portal gives
 * each agent. Cloud updates an agent by replacing its image, so nothing may run
 * `kunomax update` against one.
 */

const KUNOMAX_CLOUD_HOST_SUFFIXES = ['.agents.kunomaxagent.com', '.agents.staging-nousresearch.com']

/** Why an update target is skipped: the platform updates it. */
export const KUNOMAX_CLOUD_MANAGED = 'cloud-managed'

export function isKunomaxCloudUrl(url: null | string | undefined): boolean {
  if (!url) {
    return false
  }

  try {
    const host = new URL(url).hostname.toLowerCase()

    return KUNOMAX_CLOUD_HOST_SUFFIXES.some(suffix => host.endsWith(suffix))
  } catch {
    return false
  }
}
