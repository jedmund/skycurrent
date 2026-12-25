import type { main } from '../../wailsjs/go/models';
import { filterVisibleResults } from './ranking';
import {
  TABLE_COLUMNS,
  type ColumnDef,
  type ColumnId,
  type LiveSample,
  type ScanProgress,
  type SortKey,
} from './types';

export interface AppState {
  env: main.EnvironmentInfo | null;
  baseline: main.BaselineResult | null;
  results: main.ProbeResult[];
  activeRoutes: main.ActiveBrowserRoute[];
  routeAlert: main.RouteHealthAlert | null;
  customIPs: string[];
  favoriteIPs: string[];
  sortFavoritesFirst: boolean;
  autoRefreshSeconds: number;
  hiddenColumns: ColumnId[];
  hideFlagBanner: boolean;
  launchAtLogin: boolean;
  selectedIP: string | null;
  userPickedIP: boolean;
  defaultBrowserId: string;
  sortKey: SortKey;
  sortAsc: boolean;
  hideSimilar: boolean;
  bottomPillMode: string; // 'auto' | 'system' | 'hosts' | 'browser:<id>' (session-only)
  inspectorOpen: boolean;
  scanning: boolean;
  retestingIP: string | null;
  pinBusy: boolean;
  liveActive: boolean;
  liveIP: string | null;
  liveSamples: LiveSample[];
  progress: ScanProgress;
  scannedAt: string;
  statusText: string;
  statusTone: 'neutral' | 'good' | 'bad';
  launchMenuOpen: boolean;
  settingsOpen: boolean;
  customDialogOpen: boolean;
  customError: string;
  customBusy: boolean;
}

export function loadHiddenColumns(): ColumnId[] {
  try {
    const raw = localStorage.getItem('skycurrent.hiddenColumns');
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    const valid = new Set(TABLE_COLUMNS.filter((c) => !c.alwaysVisible).map((c) => c.id));
    return parsed.filter((id): id is ColumnId => typeof id === 'string' && valid.has(id as ColumnId));
  } catch {
    return [];
  }
}

export function saveHiddenColumns(cols: ColumnId[]) {
  try {
    localStorage.setItem('skycurrent.hiddenColumns', JSON.stringify(cols));
  } catch {
    // ignore storage quota errors
  }
}

export function loadSortFavoritesFirst(): boolean {
  try {
    return localStorage.getItem('skycurrent.sortFavoritesFirst') === 'true';
  } catch {
    return false;
  }
}

export function saveSortFavoritesFirst(val: boolean) {
  try {
    localStorage.setItem('skycurrent.sortFavoritesFirst', val ? 'true' : 'false');
  } catch {
    // ignore
  }
}

export function loadHideSimilar(): boolean {
  try {
    return localStorage.getItem('skycurrent.hideSimilar') === 'true';
  } catch {
    return false;
  }
}

export function saveHideSimilar(val: boolean) {
  try {
    localStorage.setItem('skycurrent.hideSimilar', val ? 'true' : 'false');
  } catch {
    // ignore
  }
}

export const state: AppState = {
  env: null,
  baseline: null,
  results: [],
  activeRoutes: [],
  routeAlert: null,
  customIPs: [],
  favoriteIPs: [],
  sortFavoritesFirst: loadSortFavoritesFirst(),
  autoRefreshSeconds: 0,
  hiddenColumns: loadHiddenColumns(),
  hideFlagBanner: false,
  launchAtLogin: false,
  selectedIP: null,
  userPickedIP: false,
  defaultBrowserId: '',
  sortKey: 'originTtfbMs',
  sortAsc: true,
  hideSimilar: loadHideSimilar(),
  bottomPillMode: 'auto',
  inspectorOpen: false,
  scanning: false,
  retestingIP: null,
  pinBusy: false,
  liveActive: false,
  liveIP: null,
  liveSamples: [],
  progress: { phase: 'idle', completed: 0, total: 0, message: '' },
  scannedAt: '',
  statusText: 'Ready',
  statusTone: 'neutral',
  launchMenuOpen: false,
  settingsOpen: false,
  customDialogOpen: false,
  customError: '',
  customBusy: false,
};

export function isFavoriteIP(ip: string): boolean {
  return state.favoriteIPs.includes(ip);
}

export function isColumnVisible(id: ColumnId): boolean {
  if (id === 'ip') return true;
  return !state.hiddenColumns.includes(id);
}

export function getVisibleColumns(): ColumnDef[] {
  return TABLE_COLUMNS.filter((c) => isColumnVisible(c.id));
}

export function activeBrowsersForIP(ip: string): main.BrowserInfo[] {
  return state.activeRoutes.filter((r) => r.ip === ip && r.browser).map((r) => r.browser);
}

export function getVisibleResults(): main.ProbeResult[] {
  return filterVisibleResults(state.results, {
    sortKey: state.sortKey,
    sortAsc: state.sortAsc,
    sortFavoritesFirst: state.sortFavoritesFirst,
    baselineMs: state.baseline?.ttfbMs ?? 0,
    hideSimilar: state.hideSimilar,
    pinnedIP: state.env?.pinnedIp ?? '',
    favoriteIPs: new Set(state.favoriteIPs),
    activeBrowserIPs: new Set(state.activeRoutes.map((r) => r.ip)),
  });
}

export function getBestResult(): main.ProbeResult | null {
  const valid = state.results.filter((r) => !r.error && r.originTtfbMs > 0);
  if (valid.length === 0) return null;
  return valid.reduce((best, r) => (r.originTtfbMs < best.originTtfbMs ? r : best), valid[0]);
}

export function getCurrentResult(): main.ProbeResult | null {
  const currents = state.results.filter((r) => r.isCurrent && !r.error && r.originTtfbMs > 0);
  if (currents.length > 0) {
    return currents.reduce((best, r) => (r.originTtfbMs < best.originTtfbMs ? r : best), currents[0]);
  }
  return state.results.find((r) => r.isCurrent) ?? null;
}

export function getSelectedResult(): main.ProbeResult | null {
  if (!state.selectedIP) return null;
  return state.results.find((r) => r.ip === state.selectedIP) ?? null;
}

export function getDefaultBrowser(): main.BrowserInfo | null {
  const browsers = state.env?.browsers ?? [];
  if (browsers.length === 0) return null;
  return browsers.find((b) => b.id === state.defaultBrowserId) ?? browsers[0];
}

export function getAvailableBottomPillModes(): string[] {
  const modes = state.activeRoutes.map((r) => `browser:${r.browser.id}`);
  if (state.env?.pinnedIp) {
    modes.push('hosts');
  }
  modes.push('system');
  return modes;
}

export function getResolvedBottomPillMode(): string {
  const modes = getAvailableBottomPillModes();
  if (state.bottomPillMode !== 'auto' && modes.includes(state.bottomPillMode)) {
    return state.bottomPillMode;
  }
  return modes[0] ?? 'system';
}

export function cycleBottomPillMode() {
  const modes = getAvailableBottomPillModes();
  if (modes.length <= 1) return;
  const current = getResolvedBottomPillMode();
  const idx = modes.indexOf(current);
  state.bottomPillMode = modes[idx >= 0 ? (idx + 1) % modes.length : 0];
}
