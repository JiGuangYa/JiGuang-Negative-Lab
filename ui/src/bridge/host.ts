import type { InterfaceLanguage } from './generated/studio'
export interface HostMethods {
  'host.theme': [{}, HostEvents['host.themeChanged']]
  'host.setTheme': [{ mode: string }, unknown]
  'host.setLanguage': [{ language: InterfaceLanguage }, unknown]
  'host.pick': [
    {
      kind: 'import' | 'folder' | 'flat' | 'preset' | 'savePreset' | 'template' | 'saveTemplate' | 'cube' | 'saveSheet' | 'recipe' | 'saveCard' | 'log' | 'saveLog' | 'saveAlbum'
      name?: string
    },
    string[],
  ]
  'host.reveal': [{ url: string }, void]
  'host.close': [{}, void]
  /** Closes this window and starts JNL again. */
  'host.restart': [{}, void]
  'host.window': [{ action: 'toggleFullscreen' }, void]
  'host.badge': [
    { count: number; failed: number; state?: 'none' | 'normal' | 'error' | 'paused'; percent?: number },
    void,
  ]
}
export interface HostEvents {
  'host.themeChanged': {
    accent?: string
    dark: boolean
    highContrast?: boolean
    reducedTransparency?: boolean
    reducedMotion?: boolean
    fullscreen?: boolean
    /** The text size of Windows, 1 to 2.25. */
    textScale?: number
  }
  'host.filesDropped': { paths: string[] }
  'host.openRequested': { paths: string[] }
  'host.closeRequested': {}
  'ui.browserReady': {}
  'ui.ready': {}
  'ui.releasePixels': { bufferId: string }
}
