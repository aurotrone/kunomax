import { contextBridge, ipcRenderer, webFrame, webUtils } from 'electron'

import { unwrapCloudSignInIpc } from '../../shared/src/cloud-signin-ipc'

import type { DesktopDefaultProfileChange, DesktopProfileRoute } from './desktop-profile'
import type { GatewayServiceBridge, GatewayServiceStatus } from './gateway-service-types'
import type { HudModifierApi, HudModifierStatus } from './hud-modifier-types'
import { customWindowControlsEnabled } from './window-controls'

// Which translucency the OS can back. Asked synchronously because the renderer
// needs it before its first paint, and answered by main because deciding it
// needs `os.release()` — a sandboxed preload may only require electron, events,
// timers and url, so importing node:os here throws before contextBridge runs
// and takes the ENTIRE bridge down with it (window.kunomaxDesktop undefined =>
// "Desktop IPC bridge is unavailable"). No reply means no glass, which degrades
// to an ordinary opaque window rather than a page thinned over nothing.
const translucencySupport = ipcRenderer.sendSync('kunomax:translucency:support')
const hudWindowing = ipcRenderer.sendSync('kunomax:hud:windowing')
const hudNativeDrag = hudWindowing?.nativeDrag === true

const launchFlags: { localModels?: boolean; assumeFreshInstall?: boolean; launchId?: string } | undefined =
  ipcRenderer.sendSync('kunomax:feature-flags')

// Local, sanitized skin payload for the first renderer theme paint. This does
// not wait on `gateway.ready`, so an unreachable remote primary cannot force
// the built-in palette over the skin configured on this machine.
const localSkin = ipcRenderer.sendSync('kunomax:skin:local')

// This machine's UI preferences store (#145213), read before the first paint so
// a preference set in another window or in this machine's Webapp paints at once.
const uiPreferencesSnapshot = ipcRenderer.sendSync('kunomax:ui-preferences:snapshot')

// Remember notifications even while the renderer is still booting with an old descriptor.
const endedLogins = new Set<string>()
const logoutListeners = new Set<(id: string) => void>()
ipcRenderer.on('kunomax:remote-logout', (_event, id) => {
  endedLogins.add(id)
  logoutListeners.forEach(listener => listener(id))
})

contextBridge.exposeInMainWorld('kunomaxDesktop', {
  onRemoteLogout: callback => {
    endedLogins.forEach(id => callback(id))
    logoutListeners.add(callback)

    return () => logoutListeners.delete(callback)
  },
  glassSupported: translucencySupport?.glass === true,
  translucencySupported: translucencySupport?.translucency === true,
  // Launch-flag fact: the app was started with --local, so the renderer may
  // show the local-models surfaces. Static for the window's lifetime.
  localModelsEnabled: launchFlags?.localModels === true,
  // Dev-only launch fact: an unpackaged app started with --fresh-install, so
  // onboarding treats this launch as a fresh install. Always false when packaged.
  assumeFreshInstall: launchFlags?.assumeFreshInstall === true,
  // This app launch's id: the same in every window until the app quits.
  launchId: typeof launchFlags?.launchId === 'string' ? launchFlags.launchId : undefined,
  localSkin: localSkin && typeof localSkin === 'object' ? localSkin : null,
  uiPreferences: {
    snapshot: uiPreferencesSnapshot && typeof uiPreferencesSnapshot === 'object' ? uiPreferencesSnapshot : null,
    read: () => ipcRenderer.invoke('kunomax:ui-preferences:read'),
    write: payload => ipcRenderer.invoke('kunomax:ui-preferences:write', payload),
    onChanged: callback => {
      const listener = (_event, snapshot) => callback(snapshot)
      ipcRenderer.on('kunomax:ui-preferences:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:ui-preferences:changed', listener)
    }
  },
  getConnection: (profile, opts) => ipcRenderer.invoke('kunomax:connection', profile, opts).then(unwrapCloudSignInIpc),
  // Loopback origin that hosts YouTube's player for the file:// renderer.
  getEmbedHostOrigin: () => ipcRenderer.invoke('kunomax:embed-host:origin'),
  // Registry-scoped backend resolution: { connectionId, profile } → descriptor.
  getConnectionFor: payload => ipcRenderer.invoke('kunomax:connection:for', payload).then(unwrapCloudSignInIpc),
  getProfileRoutes: (profiles, connectionId) =>
    ipcRenderer.invoke('kunomax:plugin-profile-routes', profiles, connectionId),
  relayOwnerId: () => ipcRenderer.invoke('kunomax:relay-owner-id'),
  revalidateConnection: (opts?: { connectionId?: null | string; force?: boolean; primary?: boolean }) =>
    ipcRenderer.invoke('kunomax:connection:revalidate', opts),
  getGatewayWsUrl: (profile, options) =>
    ipcRenderer
      .invoke('kunomax:gateway:ws-url', profile, options?.wake ? { wake: true } : undefined)
      .then(unwrapCloudSignInIpc),
  // Registry-scoped fresh WS URL: { connectionId, profile } → result shape of
  // getGatewayWsUrl, minted against that connection's backend.
  getGatewayWsUrlFor: payload => ipcRenderer.invoke('kunomax:gateway:ws-url-for', payload).then(unwrapCloudSignInIpc),
  // { connectionId, profile, pluginId, path } → one-use local plugin socket URL, null, or { refused: 'permission' }.
  getPluginWsUrl: payload => ipcRenderer.invoke('kunomax:plugin:ws-url', payload),
  // Union agent roster across every registered connection.
  getAgentRoster: () => ipcRenderer.invoke('kunomax:agents:roster'),
  // Main → renderer: a source the last enumeration deferred can now be enumerated (a cold-start
  // Kunomax Cloud listing resolved and named the machine awake), so a mounted roster re-pulls now
  // instead of waiting for a window focus. Carries no payload: nothing in the registry changed.
  onAgentRosterChanged: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:agents:roster-changed', listener)

    return () => ipcRenderer.removeListener('kunomax:agents:roster-changed', listener)
  },
  openSessionWindow: (sessionId, opts) => ipcRenderer.invoke('kunomax:window:openSession', sessionId, opts),
  openSessionInTerminal: (sessionId, opts) => ipcRenderer.invoke('kunomax:window:openInTerminal', sessionId, opts),
  openWindow: (options?: DesktopProfileRoute) => ipcRenderer.invoke('kunomax:window:openInstance', options),
  openBrowserWindow: tabId => ipcRenderer.invoke('kunomax:window:openBrowser', tabId),
  windowRelay: {
    send: payload => ipcRenderer.send('kunomax:window:relay', payload),
    onMessage: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:window:relay', listener)

      return () => ipcRenderer.removeListener('kunomax:window:relay', listener)
    }
  },
  onBrowserPopoutClosed: callback => {
    const listener = (_event, tabId) => callback(tabId)
    ipcRenderer.on('kunomax:browser-popout:closed', listener)

    return () => ipcRenderer.removeListener('kunomax:browser-popout:closed', listener)
  },
  claimAmbientCue: key => ipcRenderer.invoke('kunomax:ambient:claim', key),
  windowControls: {
    custom: customWindowControlsEnabled(),
    minimize: () => ipcRenderer.send('kunomax:window-control', 'minimize'),
    toggleMaximize: () => ipcRenderer.send('kunomax:window-control', 'toggle-maximize'),
    close: () => ipcRenderer.send('kunomax:window-control', 'close')
  },
  wakeIndicator: {
    getState: () => ipcRenderer.invoke('kunomax:wake-indicator:get'),
    setState: state => ipcRenderer.send('kunomax:wake-indicator:set', state),
    onState: callback => {
      const listener = (_event, state) => callback(state)
      ipcRenderer.on('kunomax:wake-indicator:state', listener)

      return () => ipcRenderer.removeListener('kunomax:wake-indicator:state', listener)
    }
  },
  chatOnboarding: {
    size: mode => ipcRenderer.send('kunomax:window:size', mode)
  },
  petOverlay: {
    // Main renderer → main process: window lifecycle + drag. `request` is
    // `{ bounds, screen }`; resolves with the screen bounds it actually used.
    open: request => ipcRenderer.invoke('kunomax:pet-overlay:open', request),
    close: () => ipcRenderer.invoke('kunomax:pet-overlay:close'),
    setBounds: bounds => ipcRenderer.send('kunomax:pet-overlay:set-bounds', bounds),
    setIgnoreMouse: ignore => ipcRenderer.send('kunomax:pet-overlay:ignore-mouse', ignore),
    // Flip the overlay focusable (and focus it) while the composer needs keys.
    setFocusable: focusable => ipcRenderer.send('kunomax:pet-overlay:set-focusable', focusable),
    // Main renderer → overlay (forwarded by main): push the latest pet state.
    pushState: payload => ipcRenderer.send('kunomax:pet-overlay:state', payload),
    // Overlay → main renderer (forwarded by main): pop back in / composer submit.
    control: payload => ipcRenderer.send('kunomax:pet-overlay:control', payload),
    // Overlay subscribes to state pushes.
    onState: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:pet-overlay:state', listener)

      return () => ipcRenderer.removeListener('kunomax:pet-overlay:state', listener)
    },
    // Main renderer subscribes to overlay control messages.
    onControl: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:pet-overlay:control', listener)

      return () => ipcRenderer.removeListener('kunomax:pet-overlay:control', listener)
    }
  },
  // HUD mode: the chrome-free floating chat. A full app renderer (own gateway)
  // sized as a floating bar, so it mounts the real composer. Main owns the
  // window; `onChanged` keeps every window's toggle truthful.
  hud: {
    nativeDrag: hudNativeDrag,
    windowing: {
      clientPlacement: hudWindowing?.clientPlacement !== false,
      controlDrag: hudWindowing?.controlDrag === true,
      nativeDrag: hudNativeDrag,
      solid: hudWindowing?.solid === true,
      workspaceTransfer: hudWindowing?.workspaceTransfer === true
    },
    open: request => ipcRenderer.invoke('kunomax:hud:open', request),
    close: () => ipcRenderer.invoke('kunomax:hud:close'),
    setIgnoreMouse: ignore => ipcRenderer.send('kunomax:hud:ignore-mouse', ignore),
    beginMove: () => ipcRenderer.send('kunomax:hud:begin-move'),
    endMove: () => ipcRenderer.send('kunomax:hud:end-move'),
    moveBy: delta => ipcRenderer.send('kunomax:hud:move-by', delta),
    setWorkspaceTransfer: transferring => ipcRenderer.send('kunomax:hud:workspace-transfer', transferring),
    setBounds: bounds => ipcRenderer.send('kunomax:hud:set-bounds', bounds),
    resetLayout: () => ipcRenderer.invoke('kunomax:hud:reset-layout'),
    // Whether the band covers the window below the bar. Main pairs it with the
    // user's translucency setting to decide the native frost (macOS vibrancy /
    // Windows 11 DWM backdrop) — see hudFrostFor.
    setFrost: showing => ipcRenderer.invoke('kunomax:hud:frost', showing),
    // The HUD tells main which session it is on; main hands that back to the
    // app window when the HUD closes, so the app can re-home onto it.
    setSession: sessionId => ipcRenderer.send('kunomax:hud:session', sessionId),
    onGoto: callback => {
      const listener = (_event, sessionId) => callback(sessionId)
      ipcRenderer.on('kunomax:hud:goto', listener)

      return () => ipcRenderer.removeListener('kunomax:hud:goto', listener)
    },
    onChanged: callback => {
      const listener = (_event, state) => callback(state)
      ipcRenderer.on('kunomax:hud:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:hud:changed', listener)
    },
    // Linux only, and silent elsewhere: where the cursor is, in page
    // coordinates, or null when it has left the window. Stands in for the
    // mousemove that `setIgnoreMouseEvents(true, { forward: true })` delivers on
    // macOS and Windows but not here.
    onCursor: callback => {
      const listener = (_event, point) => callback(point)
      ipcRenderer.on('kunomax:hud:cursor', listener)

      return () => ipcRenderer.removeListener('kunomax:hud:cursor', listener)
    },
    // Main's game-overlay watch: whether a fullscreen app (a game) is under
    // the HUD, so the renderer can step back to the low-opacity overlay
    // treatment while one owns the screen.
    onGameOverlay: callback => {
      const listener = (_event, state) => callback(state)
      ipcRenderer.on('kunomax:hud:game-overlay', listener)

      return () => ipcRenderer.removeListener('kunomax:hud:game-overlay', listener)
    }
  },
  hudModifier: {
    getSettings: () => ipcRenderer.invoke('kunomax:hud-modifier:settings:get'),
    setEnabled: enabled => ipcRenderer.invoke('kunomax:hud-modifier:settings:set', enabled),
    openPermissionSettings: () => ipcRenderer.invoke('kunomax:hud-modifier:permission'),
    onStatus: callback => {
      const listener = (_event: Electron.IpcRendererEvent, status: HudModifierStatus) => callback(status)
      ipcRenderer.on('kunomax:hud-modifier:status', listener)

      return () => ipcRenderer.removeListener('kunomax:hud-modifier:status', listener)
    }
  } satisfies HudModifierApi,
  // macOS native screenshot gesture; captures require a main-issued request.
  screenshot:
    process.platform === 'darwin'
      ? {
          getSettings: () => ipcRenderer.invoke('kunomax:screenshot:settings:get'),
          setEnabled: enabled => ipcRenderer.invoke('kunomax:screenshot:settings:set', enabled),
          openPermissionSettings: kind => ipcRenderer.invoke('kunomax:screenshot:permission', kind),
          capture: requestId => ipcRenderer.invoke('kunomax:screenshot:capture', requestId),
          onStatus: callback => {
            const listener = (_event, status) => callback(status)
            ipcRenderer.on('kunomax:screenshot:status', listener)

            return () => ipcRenderer.removeListener('kunomax:screenshot:status', listener)
          },
          onRequest: callback => {
            const channel = 'kunomax:screenshot:request'
            const listener = (_event, requestId) => callback(requestId)

            if (ipcRenderer.listenerCount(channel) === 0) {
              ipcRenderer.send('kunomax:screenshot:subscribe', true)
            }

            ipcRenderer.on(channel, listener)

            return () => {
              ipcRenderer.removeListener(channel, listener)

              if (ipcRenderer.listenerCount(channel) === 0) {
                ipcRenderer.send('kunomax:screenshot:subscribe', false)
              }
            }
          }
        }
      : undefined,
  // Quick Entry: the global-hotkey mini composer window. Main owns the OS
  // shortcut + the persisted preference; the quick window only captures text
  // and hands it back, and the primary renderer submits it through the normal
  // prompt path.
  quickEntry: {
    getSettings: () => ipcRenderer.invoke('kunomax:quick-entry:settings:get'),
    setSettings: patch => ipcRenderer.invoke('kunomax:quick-entry:settings:set', patch),
    // Invoke returns the delivery result so the draft is not lost (#85590).
    submit: payload => ipcRenderer.invoke('kunomax:quick-entry:submit', payload),
    // Main cannot invoke the primary renderer, so it receives this ack (#85590).
    ackSubmit: (correlationId, result) => ipcRenderer.send('kunomax:quick-entry:ack', { correlationId, result }),
    dismiss: () => ipcRenderer.send('kunomax:quick-entry:dismiss'),
    // Quick window only: other apps' windows by name, capture of the one picked,
    // and dropping a captured image the user removed before sending.
    listWindows: () => ipcRenderer.invoke('kunomax:quick-entry:windows'),
    captureWindow: choiceId => ipcRenderer.invoke('kunomax:quick-entry:capture-window', choiceId),
    releaseWindow: attachmentId => ipcRenderer.invoke('kunomax:quick-entry:release-window', attachmentId),
    // Primary renderer → main → quick window: gateway connection state + the
    // recent-session options the target picker offers. Main caches the latest
    // payload so a freshly spawned quick window starts from truth.
    pushState: payload => ipcRenderer.send('kunomax:quick-entry:state', payload),
    // Quick window subscribes to those pushes.
    onState: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:quick-entry:state', listener)

      return () => ipcRenderer.removeListener('kunomax:quick-entry:state', listener)
    },
    // Main → primary renderer: a submit captured by the quick window.
    onSubmit: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:quick-entry:submit', listener)

      return () => ipcRenderer.removeListener('kunomax:quick-entry:submit', listener)
    },
    // Main → quick window: you were just summoned (reset draft + refocus).
    onShown: callback => {
      const listener = () => callback()
      ipcRenderer.on('kunomax:quick-entry:shown', listener)

      return () => ipcRenderer.removeListener('kunomax:quick-entry:shown', listener)
    },
    // Main → quick window: the outcome of a submit whose relay already timed
    // out. Delivery is now KNOWN — reconcile the unknown state instead of
    // leaving the user to resend a prompt that may already be delivered.
    onLateResult: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:quick-entry:late-result', listener)

      return () => ipcRenderer.removeListener('kunomax:quick-entry:late-result', listener)
    }
  },
  getBootProgress: () => ipcRenderer.invoke('kunomax:boot-progress:get'),
  getConnectionConfig: profile => ipcRenderer.invoke('kunomax:connection-config:get', profile),
  transferSource: profile => ipcRenderer.invoke('kunomax:transfer-source', profile),
  saveConnectionConfig: payload => ipcRenderer.invoke('kunomax:connection-config:save', payload),
  applyConnectionConfig: payload => ipcRenderer.invoke('kunomax:connection-config:apply', payload),
  testConnectionConfig: payload => ipcRenderer.invoke('kunomax:connection-config:test', payload),
  // Plugin SDK host.setProfileBackend / clearProfileBackend: main confirms
  // natively before a plugin's backend serves, or stops serving, a profile.
  setProfileBackend: payload => ipcRenderer.invoke('kunomax:profile-backend:set', payload),
  confirmSetProfileBackend: payload => ipcRenderer.invoke('kunomax:profile-backend:confirm-set', payload),
  clearProfileBackend: payload => ipcRenderer.invoke('kunomax:profile-backend:clear', payload),
  confirmClearProfileBackend: payload => ipcRenderer.invoke('kunomax:profile-backend:confirm-clear', payload),
  // Opt-in OS-keychain encryption for stored gateway secrets (default off —
  // see secret-storage-policy.ts). get never touches the OS keychain.
  getSecretStorageEncryption: () => ipcRenderer.invoke('kunomax:secret-storage:get'),
  setSecretStorageEncryption: (on: boolean) => ipcRenderer.invoke('kunomax:secret-storage:set', on),
  // v2 multi-connection registry: named agent sources (local / remote / cloud / ssh).
  connections: {
    list: () => ipcRenderer.invoke('kunomax:connections:list'),
    save: payload => ipcRenderer.invoke('kunomax:connections:save', payload),
    remove: id => ipcRenderer.invoke('kunomax:connections:remove', id),
    setPrimary: id => ipcRenderer.invoke('kunomax:connections:set-primary', id),
    setLaunchMode: mode => ipcRenderer.invoke('kunomax:connections:set-launch-mode', mode),
    setLastUsed: id => ipcRenderer.invoke('kunomax:connections:set-last-used', id),
    test: id => ipcRenderer.invoke('kunomax:connections:test', id),
    updateManaged: id => ipcRenderer.invoke('kunomax:connections:update-managed', id),
    // Fan out `kunomax update` to every eligible registered connection.
    // Optional excludeIds skips rows the caller updates through another path.
    updateAll: options => ipcRenderer.invoke('kunomax:connections:update-all', options),
    // Registry lifecycle push (main → renderer): a connection was removed or
    // materially edited, so secondaries scoped to it must be disposed (and,
    // for edits, re-dialed at the new target).
    onChanged: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:connections:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:connections:changed', listener)
    }
  },
  sshConfigHosts: () => ipcRenderer.invoke('kunomax:ssh-config:hosts'),
  sshResolveHost: host => ipcRenderer.invoke('kunomax:ssh-config:resolve', host),
  probeConnectionConfig: remoteUrl => ipcRenderer.invoke('kunomax:connection-config:probe', remoteUrl),
  // `options` lets a registry-editor draft sign in BEFORE it is saved: the
  // main process settles the draft's connection id up front so the login
  // window writes into the per-connection cookie jar the saved entry will
  // read (not the legacy shared jar an unsaved URL would fall back to).
  oauthLoginConnectionConfig: (remoteUrl, options) =>
    ipcRenderer.invoke('kunomax:connection-config:oauth-login', remoteUrl, options),
  oauthLogoutConnectionConfig: remoteUrl => ipcRenderer.invoke('kunomax:connection-config:oauth-logout', remoteUrl),
  // Kunomax Cloud: one system-browser sign-in powers discovery + silent
  // per-agent sign-in (portal token exchange).
  cloud: {
    status: () => ipcRenderer.invoke('kunomax:cloud:status'),
    login: () => ipcRenderer.invoke('kunomax:cloud:login'),
    cancelLogin: () => ipcRenderer.invoke('kunomax:cloud:login-cancel'),
    loginUrl: () => ipcRenderer.invoke('kunomax:cloud:login-url'),
    logout: () => ipcRenderer.invoke('kunomax:cloud:logout'),
    discover: () => ipcRenderer.invoke('kunomax:cloud:discover'),
    agentSignIn: (dashboardUrl, agentId) => ipcRenderer.invoke('kunomax:cloud:agent-sign-in', dashboardUrl, agentId)
  },
  profile: {
    getDefault: () => ipcRenderer.invoke('kunomax:profile:default:get'),
    setDefault: (route: DesktopProfileRoute) => ipcRenderer.invoke('kunomax:profile:default:set', route),
    onDefaultChanged: (callback: (route: DesktopProfileRoute | null, change?: DesktopDefaultProfileChange) => void) => {
      const listener = (
        _event: Electron.IpcRendererEvent,
        route: DesktopProfileRoute | null,
        change?: DesktopDefaultProfileChange
      ) => callback(route, change)
      ipcRenderer.on('kunomax:profile:default:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:profile:default:changed', listener)
    },
    get: () => ipcRenderer.invoke('kunomax:profile:get'),
    remember: name => ipcRenderer.invoke('kunomax:profile:remember', name),
    importConnections: (record: Record<string, string>) =>
      ipcRenderer.invoke('kunomax:profile:connections:import', record),
    rememberConnection: (connectionId: string, profile: string) =>
      ipcRenderer.invoke('kunomax:profile:connections:remember', connectionId, profile),
    set: name => ipcRenderer.invoke('kunomax:profile:set', name)
  },
  // Main answers with its envelope (apps/shared/src/cloud-signin-ipc.ts): the
  // remote body, a refused Cloud sign-in, or an expected 404 (which Electron
  // would otherwise log with a stack), each its own variant, never by shape.
  api: request => ipcRenderer.invoke('kunomax:api', request).then(unwrapCloudSignInIpc),
  notify: payload => ipcRenderer.invoke('kunomax:notify', payload),
  notifySupported: () => ipcRenderer.invoke('kunomax:notify:supported'),
  claimStartupLatency: () => ipcRenderer.invoke('kunomax:startup-latency:claim'),
  requestMicrophoneAccess: () => ipcRenderer.invoke('kunomax:requestMicrophoneAccess'),
  readWindowBelow: () => ipcRenderer.invoke('kunomax:window:readBelow'),
  readFileDataUrl: (filePath, mode) => ipcRenderer.invoke('kunomax:readFileDataUrl', filePath, mode),
  readFileDataUrlForAttach: filePath => ipcRenderer.invoke('kunomax:readFileDataUrlForAttach', filePath),
  dataUrlReadMax: {
    get: () => ipcRenderer.invoke('kunomax:data-url-read-max:get'),
    set: maxMb => ipcRenderer.invoke('kunomax:data-url-read-max:set', maxMb)
  },
  readFileText: (filePath, options) => ipcRenderer.invoke('kunomax:readFileText', filePath, options),
  readPluginSource: (filePath: string) => ipcRenderer.invoke('kunomax:readPluginSource', filePath),
  selectPaths: options => ipcRenderer.invoke('kunomax:selectPaths', options),
  selectSavePath: options => ipcRenderer.invoke('kunomax:selectSavePath', options),
  saveTextFileAs: request => ipcRenderer.invoke('kunomax:saveTextFileAs', request),
  writeClipboard: text => ipcRenderer.invoke('kunomax:writeClipboard', text),
  readClipboard: () => ipcRenderer.invoke('kunomax:readClipboard'),
  saveGatewayFile: payload => ipcRenderer.invoke('kunomax:saveGatewayFile', payload),
  saveImageFromUrl: url => ipcRenderer.invoke('kunomax:saveImageFromUrl', url),
  contextMenuEdit: command => ipcRenderer.invoke('kunomax:context-menu:edit', command),
  contextMenuCopyImage: () => ipcRenderer.invoke('kunomax:context-menu:copy-image'),
  contextMenuSpellcheck: action => ipcRenderer.invoke('kunomax:context-menu:spellcheck', action),
  contextMenuGuestAddWord: payload => ipcRenderer.invoke('kunomax:context-menu:guest-add-word', payload),
  spellcheckDictionary: (op, word) => ipcRenderer.invoke('kunomax:spellcheck:dictionary', { op, word }),
  onContextMenuSpellcheck: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:context-menu-spellcheck', listener)

    return () => ipcRenderer.removeListener('kunomax:context-menu-spellcheck', listener)
  },
  saveImageBuffer: (data, ext, name) => ipcRenderer.invoke('kunomax:saveImageBuffer', { data, ext, name }),
  capturePreview: payload => ipcRenderer.invoke('kunomax:capturePreview', payload),
  savePastedText: text => ipcRenderer.invoke('kunomax:savePastedText', { text }),
  saveClipboardImage: () => ipcRenderer.invoke('kunomax:saveClipboardImage'),
  getPathForFile: file => {
    try {
      return webUtils.getPathForFile(file) || ''
    } catch {
      return ''
    }
  },
  normalizePreviewTarget: (target, baseDir, mode) =>
    ipcRenderer.invoke('kunomax:normalizePreviewTarget', target, baseDir, mode),
  watchPreviewFile: url => ipcRenderer.invoke('kunomax:watchPreviewFile', url),
  watchDirectory: dir => ipcRenderer.invoke('kunomax:watchDirectory', dir),
  stopPreviewFileWatch: id => ipcRenderer.invoke('kunomax:stopPreviewFileWatch', id),
  setActiveWork: payload => ipcRenderer.send('kunomax:active-work', payload),
  scheduleStreamWorkWake: (token, delayMs) => ipcRenderer.send('kunomax:stream-work-wake', { token, delayMs }),
  onStreamWorkWake: callback => {
    const listener = (_event, token) => callback(token)
    ipcRenderer.on('kunomax:stream-work-ready', listener)

    return () => ipcRenderer.removeListener('kunomax:stream-work-ready', listener)
  },
  setTitleBarTheme: payload => ipcRenderer.send('kunomax:titlebar-theme', payload),
  setNativeTheme: mode => ipcRenderer.send('kunomax:native-theme', mode),
  setTranslucency: payload => ipcRenderer.send('kunomax:translucency', payload),
  setKeepAwake: mode => ipcRenderer.send('kunomax:keep-awake', mode),
  // Once per computer, after a timed sleep interrupted a turn with keep-awake off.
  onKeepAwakeOffer: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:keep-awake-offer', listener)

    return () => ipcRenderer.removeListener('kunomax:keep-awake-offer', listener)
  },
  minimizeToTray: {
    get: () => ipcRenderer.invoke('kunomax:minimize-to-tray:get'),
    set: on => ipcRenderer.invoke('kunomax:minimize-to-tray:set', on),
    onChanged: callback => {
      const listener = (_event, status) => callback(status)
      ipcRenderer.on('kunomax:minimize-to-tray:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:minimize-to-tray:changed', listener)
    }
  },
  gatewayService: {
    get: () => ipcRenderer.invoke('kunomax:gateway-service:get'),
    set: enabled => ipcRenderer.invoke('kunomax:gateway-service:set', enabled),
    onChanged: callback => {
      const listener = (_event: unknown, status: GatewayServiceStatus) => callback(status)
      ipcRenderer.on('kunomax:gateway-service:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:gateway-service:changed', listener)
    }
  } satisfies GatewayServiceBridge,
  setDisableF12: blocked => ipcRenderer.send('kunomax:devtools:disable-f12', blocked),
  setF12ShortcutActive: active => ipcRenderer.send('kunomax:f12ShortcutActive', Boolean(active)),
  onF12Shortcut: callback => {
    const listener = (_event, input) => callback(input)
    ipcRenderer.on('kunomax:f12-shortcut', listener)

    return () => ipcRenderer.removeListener('kunomax:f12-shortcut', listener)
  },
  setArchiveUndoShortcutActive: active => ipcRenderer.send('kunomax:archiveUndoShortcutActive', Boolean(active)),
  onUndoShortcut: callback => {
    const listener = (_event: Electron.IpcRendererEvent, source?: 'menu') => callback(source)
    ipcRenderer.on('kunomax:undo-shortcut', listener)

    return () => ipcRenderer.removeListener('kunomax:undo-shortcut', listener)
  },
  setPreviewShortcutActive: active => ipcRenderer.send('kunomax:previewShortcutActive', Boolean(active)),
  setPreviewGuestHidden: (webContentsId, hidden) =>
    ipcRenderer.send('kunomax:preview-guest-hidden', { webContentsId, hidden: Boolean(hidden) }),
  beginPreviewGuestActivity: webContentsId => ipcRenderer.invoke('kunomax:preview-guest-activity:begin', webContentsId),
  endPreviewGuestActivity: token => ipcRenderer.invoke('kunomax:preview-guest-activity:end', token),
  executePreviewGuestScript: (token, code) => ipcRenderer.invoke('kunomax:preview-guest-activity:script', token, code),
  syncPreviewSignins: request => ipcRenderer.invoke('kunomax:preview-signins:sync', request),
  migratePreviewSigninsForProfile: (request: { oldProfile: string; newProfile: string }) =>
    ipcRenderer.invoke('kunomax:preview-signins:profile-renamed', request),
  dropPreviewSigninsForProfile: (request: { profile: string }) =>
    ipcRenderer.invoke('kunomax:preview-signins:profile-deleted', request),
  openExternal: url => ipcRenderer.invoke('kunomax:openExternal', url),
  freeTierChallenge: {
    // Load the account service's challenge page in a hidden window (revealed
    // only if the page asks for the human). Resolves with how it ended.
    run: request => ipcRenderer.invoke('kunomax:freeTierChallenge:run', request)
  },
  mcpOauth: {
    // One-shot loopback listener for MCP OAuth against remote backends: bind
    // on this machine, hand redirectUri to mcp.servers.oauth.start, then wait
    // for the provider redirect and relay code/state via oauth.callback.
    listen: () => ipcRenderer.invoke('kunomax:mcp-oauth:listen'),
    wait: (id, timeoutMs) => ipcRenderer.invoke('kunomax:mcp-oauth:wait', id, timeoutMs),
    cancel: id => ipcRenderer.invoke('kunomax:mcp-oauth:cancel', id)
  },
  openPreviewInBrowser: url => ipcRenderer.invoke('kunomax:openPreviewInBrowser', url),
  reachPreviewUrl: url => ipcRenderer.invoke('kunomax:preview:reach', url),
  setActiveConnectionRoute: route => ipcRenderer.send('kunomax:connection:active-route', route),
  fetchLinkTitle: url => ipcRenderer.invoke('kunomax:fetchLinkTitle', url),
  resolveFavicon: url => ipcRenderer.invoke('kunomax:resolveFavicon', url),
  sanitizeWorkspaceCwd: cwd => ipcRenderer.invoke('kunomax:workspace:sanitize', cwd),
  settings: {
    getDefaultProjectDir: () => ipcRenderer.invoke('kunomax:setting:defaultProjectDir:get'),
    setDefaultProjectDir: dir => ipcRenderer.invoke('kunomax:setting:defaultProjectDir:set', dir),
    pickDefaultProjectDir: () => ipcRenderer.invoke('kunomax:setting:defaultProjectDir:pick')
  },
  preparedSubmissions: {
    read: () => ipcRenderer.invoke('kunomax:prepared-submissions:read'),
    update: (key, entry) => ipcRenderer.invoke('kunomax:prepared-submissions:update', key, entry),
    compareAndSet: (key, expected, entry) =>
      ipcRenderer.invoke('kunomax:prepared-submissions:compare-and-set', key, expected, entry)
  },
  zoom: {
    // Current zoom of this window, as { level, percent }.
    get: () => ipcRenderer.invoke('kunomax:zoom:get'),
    // Synchronous zoom factor (1 = 100%). Coordinate math needs it in the
    // same tick as the event it converts, so no IPC round-trip here.
    factor: () => webFrame.getZoomFactor(),
    setPercent: percent => ipcRenderer.send('kunomax:zoom:set-percent', percent),
    // Fires on every zoom change, including the Ctrl/Cmd +/-/0 shortcuts,
    // so the settings UI can stay in sync with the keyboard.
    onChanged: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:zoom:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:zoom:changed', listener)
    }
  },
  revealLogs: () => ipcRenderer.invoke('kunomax:logs:reveal'),
  takeCrashRecoveryNotices: () => ipcRenderer.invoke('kunomax:crash-notice:take'),
  getRecentLogs: () => ipcRenderer.invoke('kunomax:logs:recent'),
  // Fire-and-forget: persists a renderer error-boundary catch (with component
  // stack) to desktop.log so crashes survive the window (#79428).
  reportRendererError: report => ipcRenderer.send('kunomax:logs:renderer-error', report),
  logLine: (line: string): void => ipcRenderer.send('kunomax:logs:renderer-line', line),
  readDir: dirPath => ipcRenderer.invoke('kunomax:fs:readDir', dirPath),
  gitRoot: startPath => ipcRenderer.invoke('kunomax:fs:gitRoot', startPath),
  revealPath: targetPath => ipcRenderer.invoke('kunomax:fs:reveal', targetPath),
  openDir: dirPath => ipcRenderer.invoke('kunomax:fs:openDir', dirPath),
  desktopPluginsRoot: () => ipcRenderer.invoke('kunomax:fs:desktopPluginsRoot'),
  reconcileDesktopPlugins: async () => (await ipcRenderer.invoke('kunomax:fs:reconcileDesktopPlugins')).published,
  reconcileDesktopPluginsReport: () => ipcRenderer.invoke('kunomax:fs:reconcileDesktopPlugins'),
  adoptDesktopHalf: payload => ipcRenderer.invoke('kunomax:fs:adoptDesktopHalf', payload),
  logsRoot: (profile?: string) => ipcRenderer.invoke('kunomax:fs:logsRoot', profile),
  renamePath: (targetPath, newName) => ipcRenderer.invoke('kunomax:fs:rename', targetPath, newName),
  writeTextFile: (filePath, content) => ipcRenderer.invoke('kunomax:fs:writeText', filePath, content),
  trashPath: targetPath => ipcRenderer.invoke('kunomax:fs:trash', targetPath),
  pluginFiles: {
    request: (pluginId, labels) => ipcRenderer.invoke('kunomax:pluginFiles:request', pluginId, labels),
    grants: pluginId => ipcRenderer.invoke('kunomax:pluginFiles:grants', pluginId),
    revoke: (pluginId, folderId) => ipcRenderer.invoke('kunomax:pluginFiles:revoke', pluginId, folderId),
    op: (pluginId, request) => ipcRenderer.invoke('kunomax:pluginFiles:op', pluginId, request),
    onChanged: callback => {
      const listener = (_event, change) => callback(change)
      ipcRenderer.on('kunomax:pluginFiles:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:pluginFiles:changed', listener)
    }
  },
  git: {
    worktreeList: repoPath => ipcRenderer.invoke('kunomax:git:worktreeList', repoPath),
    worktreeAdd: (repoPath, options) => ipcRenderer.invoke('kunomax:git:worktreeAdd', repoPath, options),
    worktreeRemove: (repoPath, worktreePath, options) =>
      ipcRenderer.invoke('kunomax:git:worktreeRemove', repoPath, worktreePath, options),
    branchSwitch: (repoPath, branch) => ipcRenderer.invoke('kunomax:git:branchSwitch', repoPath, branch),
    branchList: repoPath => ipcRenderer.invoke('kunomax:git:branchList', repoPath),
    baseBranchList: repoPath => ipcRenderer.invoke('kunomax:git:baseBranchList', repoPath),
    repoStatus: repoPath => ipcRenderer.invoke('kunomax:git:repoStatus', repoPath),
    fileDiff: (repoPath, filePath) => ipcRenderer.invoke('kunomax:git:fileDiff', repoPath, filePath),
    scanRepos: (roots, options) => ipcRenderer.invoke('kunomax:git:scanRepos', roots, options),
    review: {
      list: (repoPath, scope, baseRef) => ipcRenderer.invoke('kunomax:git:review:list', repoPath, scope, baseRef),
      diff: (repoPath, filePath, scope, baseRef, staged) =>
        ipcRenderer.invoke('kunomax:git:review:diff', repoPath, filePath, scope, baseRef, staged),
      stage: (repoPath, filePath) => ipcRenderer.invoke('kunomax:git:review:stage', repoPath, filePath),
      unstage: (repoPath, filePath) => ipcRenderer.invoke('kunomax:git:review:unstage', repoPath, filePath),
      revert: (repoPath, filePath) => ipcRenderer.invoke('kunomax:git:review:revert', repoPath, filePath),
      revParse: (repoPath, ref) => ipcRenderer.invoke('kunomax:git:review:revParse', repoPath, ref),
      commit: (repoPath, message, push) => ipcRenderer.invoke('kunomax:git:review:commit', repoPath, message, push),
      commitContext: repoPath => ipcRenderer.invoke('kunomax:git:review:commitContext', repoPath),
      push: repoPath => ipcRenderer.invoke('kunomax:git:review:push', repoPath),
      shipInfo: repoPath => ipcRenderer.invoke('kunomax:git:review:shipInfo', repoPath),
      prList: (repoPath, branches, numbers) =>
        ipcRenderer.invoke('kunomax:git:review:prList', repoPath, branches, numbers),
      createPr: repoPath => ipcRenderer.invoke('kunomax:git:review:createPr', repoPath)
    }
  },
  terminal: {
    attach: id => ipcRenderer.invoke('kunomax:terminal:attach', id),
    cwd: id => ipcRenderer.invoke('kunomax:terminal:cwd', id),
    dispose: id => ipcRenderer.invoke('kunomax:terminal:dispose', id),
    resize: (id, size) => ipcRenderer.invoke('kunomax:terminal:resize', id, size),
    start: options => ipcRenderer.invoke('kunomax:terminal:start', options),
    write: (id, data) => ipcRenderer.invoke('kunomax:terminal:write', id, data),
    onData: (id, callback) => {
      const channel = `kunomax:terminal:${id}:data`
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on(channel, listener)

      return () => ipcRenderer.removeListener(channel, listener)
    },
    onExit: (id, callback) => {
      const channel = `kunomax:terminal:${id}:exit`
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on(channel, listener)

      return () => ipcRenderer.removeListener(channel, listener)
    }
  },
  userDevice: {
    state: () => ipcRenderer.invoke('kunomax:user-device:state'),
    setMode: (agent, mode) => ipcRenderer.invoke('kunomax:user-device:set-mode', agent, mode),
    forgetAgent: (agent, renamedTo) => ipcRenderer.invoke('kunomax:user-device:forget-agent', agent, renamedTo),
    authorize: (params, agent, consented) =>
      ipcRenderer.invoke('kunomax:user-device:authorize', params, agent, consented === true),
    exec: (params, agent) => ipcRenderer.invoke('kunomax:user-device:exec', params, agent),
    cancel: (params, agent) => ipcRenderer.invoke('kunomax:user-device:cancel', params, agent),
    release: (params, agent) => ipcRenderer.invoke('kunomax:user-device:release', params, agent),
    onChanged: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:user-device:changed', listener)

      return () => ipcRenderer.removeListener('kunomax:user-device:changed', listener)
    }
  },
  onClosePreviewRequested: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:close-preview-requested', listener)

    return () => ipcRenderer.removeListener('kunomax:close-preview-requested', listener)
  },
  onPreviewNav: callback => {
    const listener = (_event, command, requestId?: unknown) => {
      const claimed = callback(command) === true

      if (typeof requestId === 'number') {
        ipcRenderer.send('kunomax:preview-nav-result', requestId, claimed)
      }
    }

    ipcRenderer.on('kunomax:preview-nav', listener)

    return () => ipcRenderer.removeListener('kunomax:preview-nav', listener)
  },
  onOpenFolderRequested: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:open-folder-requested', listener)

    return () => ipcRenderer.removeListener('kunomax:open-folder-requested', listener)
  },
  onOpenUpdatesRequested: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:open-updates', listener)

    return () => ipcRenderer.removeListener('kunomax:open-updates', listener)
  },
  onDeepLink: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:deep-link', listener)

    return () => ipcRenderer.removeListener('kunomax:deep-link', listener)
  },
  signalDeepLinkReady: () => ipcRenderer.invoke('kunomax:deep-link-ready'),
  // A pop-out's Sign in to Kunomax: the main window runs it (electron/cloud-signin-window.ts).
  requestCloudSignIn: () => ipcRenderer.send('kunomax:cloud-signin:request'),
  takeCloudSignInRequest: () => ipcRenderer.invoke('kunomax:cloud-signin:take'),
  onCloudSignInRequested: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:cloud-signin:start', listener)

    return () => ipcRenderer.removeListener('kunomax:cloud-signin:start', listener)
  },
  // The main window's sign-in succeeded: every window hears it (a parked Cloud machine redials).
  cloudSignInDone: () => ipcRenderer.send('kunomax:cloud-signin:done'),
  onCloudSignedIn: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:cloud-signin:signed-in', listener)

    return () => ipcRenderer.removeListener('kunomax:cloud-signin:signed-in', listener)
  },
  probePluginRepo: payload => ipcRenderer.invoke('kunomax:plugin:probe', payload),
  installDesktopPlugin: payload => ipcRenderer.invoke('kunomax:plugin:installDesktop', payload),
  removeDesktopPlugin: payload => ipcRenderer.invoke('kunomax:plugin:removeDesktop', payload),
  onWindowStateChanged: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:window-state-changed', listener)

    return () => ipcRenderer.removeListener('kunomax:window-state-changed', listener)
  },
  onFocusSession: callback => {
    const listener = (_event, sessionId) => callback(sessionId)
    ipcRenderer.on('kunomax:focus-session', listener)

    return () => ipcRenderer.removeListener('kunomax:focus-session', listener)
  },
  onNotificationAction: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:notification-action', listener)

    return () => ipcRenderer.removeListener('kunomax:notification-action', listener)
  },
  onNotificationActivate: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:notification-activate', listener)

    return () => ipcRenderer.removeListener('kunomax:notification-activate', listener)
  },
  onExternalOpenFailed: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:external-open-failed', listener)

    return () => ipcRenderer.removeListener('kunomax:external-open-failed', listener)
  },
  onPreviewFileChanged: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:preview-file-changed', listener)

    return () => ipcRenderer.removeListener('kunomax:preview-file-changed', listener)
  },
  onBackendExit: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:backend-exit', listener)

    return () => ipcRenderer.removeListener('kunomax:backend-exit', listener)
  },
  // Soft gateway-mode apply finished tearing down the primary backend. Renderer
  // should wipe session lists + re-dial without a window reload. `detail.profile`
  // names the one profile whose route moved (a plugin's setProfileBackend).
  onConnectionApplied: callback => {
    const listener = (_event, detail) => callback(detail && typeof detail === 'object' ? detail : {})
    ipcRenderer.on('kunomax:connection:applied', listener)

    return () => ipcRenderer.removeListener('kunomax:connection:applied', listener)
  },
  onPowerResume: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:power-resume', listener)

    return () => ipcRenderer.removeListener('kunomax:power-resume', listener)
  },
  // AC ↔ battery transitions; renderers slow their backstop polls on battery.
  getOnBattery: () => ipcRenderer.invoke('kunomax:power-battery:get'),
  onBatteryChanged: callback => {
    const listener = (_event, onBattery) => callback(Boolean(onBattery))
    ipcRenderer.on('kunomax:power-battery', listener)

    return () => ipcRenderer.removeListener('kunomax:power-battery', listener)
  },
  // Whether the user is at this computer, by the OS idle clock where one is trustworthy.
  presence: {
    get: () => ipcRenderer.invoke('kunomax:presence:get'),
    onChange: callback => {
      const listener = (_event, snapshot) => callback(snapshot)
      ipcRenderer.on('kunomax:presence', listener)

      return () => ipcRenderer.removeListener('kunomax:presence', listener)
    }
  },
  onBootProgress: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:boot-progress', listener)

    return () => ipcRenderer.removeListener('kunomax:boot-progress', listener)
  },
  // First-launch bootstrap progress -- emitted by the install.ps1 stage
  // runner in main.ts (apps/desktop/electron/bootstrap-runner.ts).
  // Renderer's install overlay subscribes to live events and queries the
  // current snapshot via getBootstrapState() to recover after a devtools
  // reload mid-bootstrap.
  getBootstrapState: () => ipcRenderer.invoke('kunomax:bootstrap:get'),
  probeLocalBackend: () => ipcRenderer.invoke('kunomax:local-backend:probe'),
  continueBootstrapLocal: () => ipcRenderer.invoke('kunomax:bootstrap:continue-local'),
  recycleBackend: profile => ipcRenderer.invoke('kunomax:backend:recycle', profile),
  resetBootstrap: () => ipcRenderer.invoke('kunomax:bootstrap:reset'),
  updateHold: {
    recheck: () => ipcRenderer.invoke('kunomax:update-hold:recheck'),
    quit: () => ipcRenderer.invoke('kunomax:update-hold:quit'),
    startAnyway: (request: { holdId: string; confirmed: true }) =>
      ipcRenderer.invoke('kunomax:update-hold:start-anyway', request)
  },
  repairBootstrap: () => ipcRenderer.invoke('kunomax:bootstrap:repair'),
  cancelBootstrap: () => ipcRenderer.invoke('kunomax:bootstrap:cancel'),
  onBootstrapEvent: callback => {
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('kunomax:bootstrap:event', listener)

    return () => ipcRenderer.removeListener('kunomax:bootstrap:event', listener)
  },
  getVersion: (scope?: { connectionId?: string; profile?: string }) => ipcRenderer.invoke('kunomax:version', scope),
  relaunchApp: () => ipcRenderer.invoke('kunomax:app:relaunch'),
  getMachineProfile: () => ipcRenderer.invoke('kunomax:machine:profile'),
  getRemoteDisplayReason: () => ipcRenderer.invoke('kunomax:get-remote-display-reason'),
  uninstall: {
    summary: () => ipcRenderer.invoke('kunomax:uninstall:summary'),
    run: mode => ipcRenderer.invoke('kunomax:uninstall:run', { mode }),
    openAppsSettings: () => ipcRenderer.invoke('kunomax:uninstall:openAppsSettings')
  },
  updates: {
    check: opts => ipcRenderer.invoke('kunomax:updates:check', opts),
    apply: opts => ipcRenderer.invoke('kunomax:updates:apply', opts),
    setChannel: name => ipcRenderer.invoke('kunomax:updates:channel:set', name),
    getPrestage: () => ipcRenderer.invoke('kunomax:updates:prestage:get'),
    setPrestage: enabled => ipcRenderer.invoke('kunomax:updates:prestage:set', enabled),
    onStatus: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:updates:status', listener)

      return () => ipcRenderer.removeListener('kunomax:updates:status', listener)
    },
    onProgress: callback => {
      const listener = (_event, payload) => callback(payload)
      ipcRenderer.on('kunomax:updates:progress', listener)

      return () => ipcRenderer.removeListener('kunomax:updates:progress', listener)
    },
    takePendingRun: () => ipcRenderer.invoke('kunomax:updates:metric:take'),
    ackPendingRun: sent => ipcRenderer.invoke('kunomax:updates:metric:ack', sent),
    onPendingRun: callback => {
      const listener = () => callback()
      ipcRenderer.on('kunomax:updates:metric:pending', listener)

      return () => ipcRenderer.removeListener('kunomax:updates:metric:pending', listener)
    }
  },
  desktopMetrics: {
    setEnabled: (on, profile) => ipcRenderer.invoke('kunomax:desktop-metrics:set-enabled', on, profile),
    takeRendererCrashes: () => ipcRenderer.invoke('kunomax:desktop-metrics:crash:take'),
    ackRendererCrashes: sent => ipcRenderer.invoke('kunomax:desktop-metrics:crash:ack', sent)
  },
  themes: {
    fetchMarketplace: id => ipcRenderer.invoke('kunomax:vscode-theme:fetch', id),
    searchMarketplace: query => ipcRenderer.invoke('kunomax:vscode-theme:search', query)
  },
  // Find-in-page (Ctrl/Cmd+F): delegates to Electron's
  // webContents.findInPage on the IPC sender's window so a Cmd+F pressed
  // in a secondary session window searches THAT window, not the primary.
  // `onFoundInPage` returns the unsubscribe fn; the renderer wires it via
  // `initFindInPageListener` in store/find-in-page.ts and tears it down
  // when the FindBar unmounts.
  findInPage: (query, options) => ipcRenderer.invoke('kunomax:find-in-page', query, options),
  stopFindInPage: () => ipcRenderer.invoke('kunomax:stop-find-in-page'),
  onFoundInPage: callback => {
    const listener = (_event, result) => callback(result)
    ipcRenderer.on('kunomax:found-in-page', listener)

    return () => ipcRenderer.removeListener('kunomax:found-in-page', listener)
  },
  // Main-process `before-input-event` forwards Ctrl/Cmd+F here so renderer
  // can open the FindBar even when the GTK compositor has already grabbed
  // the chord at the windowing layer (#81727).
  onOpenFindBarRequested: callback => {
    const listener = () => callback()
    ipcRenderer.on('kunomax:open-find-bar', listener)

    return () => ipcRenderer.removeListener('kunomax:open-find-bar', listener)
  }
})