/**
 * Which persisted keys are machine-level UI preferences (#145213).
 *
 * Only these leave localStorage for the machine's shared store, so native
 * Desktop and every browser that opens this machine's Webapp show the same
 * choices. Scoped families keep their scope inside the key name (a
 * `….profile.<name>` or per-connection suffix): only the location changes.
 *
 * Deliberately NOT here (they stay in this browser/window):
 * - credentials, grants and connection config: gateway registry, custom model
 *   endpoints, plugin decisions and preview-script grants, embed permissions;
 * - per-window or per-device runtime state: layout tree, open tiles and tabs,
 *   last route/session, scroll, zoom, pet and popout geometry, keep-awake;
 * - drafts, queues, journals and caches: composer queue, in-flight turns,
 *   pending/prepared submissions, previews, pricing, backend skin cache, the
 *   "provider configured" onboarding cache (each backend answers that itself);
 * - one-off notices: butterbar, update and real-profile prompts.
 */

const SHARED_KEYS: ReadonlySet<string> = new Set([
  // Appearance.
  'kunomax-desktop-theme-v2',
  'kunomax-desktop-mode-v1',
  'kunomax-desktop-profile-themes-v1',
  'kunomax-desktop-profile-modes-v1',
  'kunomax-desktop-user-themes-v1',
  'kunomax.desktop.backdrop.v1',
  'kunomax.desktop.chat-text-scale.v1',
  'kunomax.desktop.edgeHoverReveal.v1',
  'kunomax.desktop.interfaceMode.v1',
  'kunomax.desktop.portalAccent.v1',
  'kunomax.desktop.portalArtwork.v1',
  'kunomax.desktop.portalDensity.v1',
  'kunomax.desktop.portalReadingWidth.v1',
  'kunomax.desktop.portalSidebarStyle.v1',
  'kunomax.desktop.textDirection',
  'kunomax.desktop.translucency.v2',
  'kunomax.desktop.user-bubble-transparency.v1',
  // Sessions sidebar and profile rail.
  'kunomax.desktop.agentShell.v1',
  'kunomax.desktop.agentsGroupedByWorkspace',
  'kunomax.desktop.profileColors',
  'kunomax.desktop.profileOrder',
  'kunomax.desktop.profileRailVisible',
  'kunomax.desktop.sessionListDensity',
  'kunomax.desktop.sessionOrder',
  'kunomax.desktop.sessionOrder.manual',
  'kunomax.desktop.showAllProfiles',
  'kunomax.desktop.sidebarAgentsGrouped.allProfiles',
  'kunomax.desktop.sidebarCardRows',
  'kunomax.desktop.sidebarGrouping',
  'kunomax.desktop.sidebarGrouping.allProfiles',
  'kunomax.desktop.sidebarHideMessaging',
  'kunomax.desktop.sidebarRowMeta',
  'kunomax.desktop.sidebarShowAllSessions',
  'kunomax.desktop.sidebarShowArchived',
  'kunomax.desktop.sidebarSortKey',
  // Status bar.
  'kunomax.desktop.statusbarHidden.v2',
  'kunomax.desktop.statusbarOrder.v1',
  'kunomax.desktop.statusbarVisible.v2',
  // Transcript and tools.
  'kunomax.desktop.hideThreadTimeline',
  'kunomax.desktop.reasoning.collapsedByDefault',
  'kunomax.desktop.toolView.hideCodeDiffs',
  'kunomax.desktop.toolView.technical',
  // Shell, panes and behaviour.
  'kunomax.desktop.alwaysExternalLinks.v1',
  'kunomax.desktop.capabilities.catalogCardView',
  'kunomax.desktop.composerAutopredict.v1',
  'kunomax.desktop.composerPopout.enabled',
  'kunomax.desktop.composerPopout.gesturesEnabled',
  'kunomax.desktop.files.showIgnored',
  'kunomax.desktop.keybinds',
  'kunomax.desktop.layoutPresets.v2',
  'kunomax.desktop.panesFlipped',
  'kunomax.desktop.tabStripDefault',
  'kunomax.desktop.titlebarAppActions',
  // Guidance: what the user already skipped, saw or dismissed does not come
  // back in every new browser or origin (#145600).
  'kunomax-onboarding-skipped-v1',
  'kunomax.desktop.guidance.v1',
  'kunomax.desktop.tips.last.v1',
  'kunomax.desktop.tips.next.v1',
  'kunomax.desktop.tips.retired.v1',
  'kunomax.desktop.tips.rotation.v1',
  'kunomax.desktop.tips.shownAt.v1',
  'kunomax.desktop.tours.v1',
  // Sound and media.
  'kunomax.desktop.autoSpeakReplies',
  'kunomax.desktop.completionSoundVariantId',
  'kunomax.desktop.completionSoundVolume',
  'kunomax.desktop.hapticsMuted',
  'kunomax.desktop.videoPlaybackSpeed',
  // Model picker.
  'kunomax.desktop.collapsed-providers',
  'kunomax.desktop.favorite-models',
  // visible-models is a diff against known-models: they only make sense together.
  'kunomax.desktop.known-models',
  'kunomax.desktop.model-presets',
  'kunomax.desktop.visible-models'
])

/** Families whose scope rides in the key suffix (gateway aliases/order/collapsed). */
const SHARED_PREFIXES: readonly string[] = ['kunomax.desktop.sidebar.gatewayGroups.v1.']

export function isSharedPreferenceKey(key: string): boolean {
  return SHARED_KEYS.has(key) || SHARED_PREFIXES.some(prefix => key.startsWith(prefix))
}
