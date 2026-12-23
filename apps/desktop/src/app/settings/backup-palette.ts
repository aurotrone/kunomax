import type { Translations } from '@/i18n'
import { servedByKunomaxCloud } from '@/lib/kunomax-cloud-host'
import { Archive, CloudUpload, type IconComponent } from '@/lib/icons'

export const BACKUP_SETTINGS_HREF = '/settings?tab=backup'

/** The query param naming the cloud agent to preselect in the transfer list. */
export const CLOUD_AGENT_PARAM = 'cloudAgent'

/** `?section=transfer` lands on the Transfer to Kunomax Cloud section (its machine step), not the top. */
export const BACKUP_SECTION_PARAM = 'section'
export const TRANSFER_SECTION = 'transfer'
export const TRANSFER_SECTION_ID = 'backup-transfer-to-cloud'
export const TRANSFER_SETTINGS_HREF = `${BACKUP_SETTINGS_HREF}&${BACKUP_SECTION_PARAM}=${TRANSFER_SECTION}`

/** The old `/move-to-cloud?agent=<name>` route (the portal's `kunomax://open/move-to-cloud` link)
 *  → Settings ▸ Backup & Transfer, keeping the agent it names. */
export function backupSettingsHrefForLegacy(search: string): string {
  const agent = (new URLSearchParams(search).get('agent') ?? '').trim()

  return agent ? `${BACKUP_SETTINGS_HREF}&${new URLSearchParams({ [CLOUD_AGENT_PARAM]: agent })}` : BACKUP_SETTINGS_HREF
}

export interface BackupPaletteEntry {
  icon: IconComponent
  id: string
  keywords: string[]
  label: string
}

/** The ⌘K rows that open Settings ▸ Backup & Transfer: one per task. A Webapp Kunomax Cloud serves
 *  is a cloud agent itself, so it gets the backup row only. */
export function backupPaletteEntries(t: Translations): BackupPaletteEntry[] {
  const copy = t.settings.backup

  return [
    {
      icon: Archive,
      id: 'backup-agent',
      keywords: ['backup', 'export', 'archive', 'save', 'download', 'settings'],
      label: copy.backupCommand
    },
    ...(servedByKunomaxCloud()
      ? []
      : [
          {
            icon: CloudUpload,
            id: 'transfer-to-cloud',
            keywords: ['move', 'migrate', 'cloud', 'kunomax cloud', 'upload', 'transfer', 'replace', 'settings'],
            label: copy.transferCommand
          }
        ])
  ]
}
