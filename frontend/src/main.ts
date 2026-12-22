import './style.css';
import vivaldiSvg from './assets/browsers/vivaldi.svg';
import chromeSvg from './assets/browsers/chrome.svg';
import ironSvg from './assets/browsers/iron.svg';
import edgeSvg from './assets/browsers/edge.svg';
import braveSvg from './assets/browsers/brave.svg';
import chromiumSvg from './assets/browsers/chromium.svg';
import {
  AddAndTestIP,
  ClearBrowserOverride,
  ClearFavoriteIPs,
  GetEnvironment,
  GetLaunchFlag,
  LaunchBrowser,
  PinIP,
  QuitApp,
  RemoveCustomIP,
  RetestIP,
  RunScan,
  SetAutoRefreshInterval,
  SetDefaultBrowser,
  SetHideFlagBanner,
  SetLaunchAtLogin,
  StartLiveMonitor,
  StopLiveMonitor,
  ToggleFavoriteIP,
  UnpinIP,
} from '../wailsjs/go/main/App';
import { main } from '../wailsjs/go/models';
import { ClipboardSetText, EventsOn } from '../wailsjs/runtime/runtime';

interface ScanProgress {
  phase: string;
  completed: number;
  total: number;
  message: string;
}

interface LiveSample {
  ip: string;
  ttfbMs: number;
  edgePingMs: number;
  timestamp: string;
  seq: number;
  error?: string;
}

type SortKey = 'ip' | 'favorite' | 'location' | 'resolver' | 'edgePingMs' | 'originTtfbMs' | 'delta';
type FilterMode = 'all' | 'clusters';
type ColumnId = 'ip' | 'favorite' | 'location' | 'resolver' | 'edge' | 'originTtfb' | 'vsTokyo';

interface ColumnDef {
  id: ColumnId;
  label: string;
  headerText: string;
  sortKey: SortKey;
  alwaysVisible?: boolean;
  align?: 'left' | 'center' | 'right';
  width: string;
}

const TABLE_COLUMNS: ColumnDef[] = [
  { id: 'ip', label: 'Akamai Edge', headerText: 'Akamai Edge', sortKey: 'ip', alwaysVisible: true, align: 'left', width: '25%' },
  { id: 'favorite', label: 'Favorite', headerText: '★', sortKey: 'favorite', align: 'center', width: '40px' },
  { id: 'location', label: 'Location', headerText: 'Location', sortKey: 'location', align: 'left', width: '16%' },
  { id: 'resolver', label: 'Resolver', headerText: 'Resolver', sortKey: 'resolver', align: 'left', width: '16%' },
  { id: 'edge', label: 'Edge', headerText: 'Edge', sortKey: 'edgePingMs', align: 'right', width: '11%' },
  { id: 'originTtfb', label: 'Origin TTFB', headerText: 'Origin TTFB', sortKey: 'originTtfbMs', align: 'right', width: '14%' },
  { id: 'vsTokyo', label: 'vs Tokyo', headerText: 'vs Tokyo', sortKey: 'delta', align: 'right', width: '13%' },
];

const AUTO_REFRESH_OPTIONS: { seconds: number; label: string; short: string | null }[] = [
  { seconds: 0, label: 'Off', short: null },
  { seconds: 60, label: 'Every 1 minute', short: '1m' },
  { seconds: 120, label: 'Every 2 minutes', short: '2m' },
  { seconds: 300, label: 'Every 5 minutes', short: '5m' },
  { seconds: 600, label: 'Every 10 minutes', short: '10m' },
  { seconds: 900, label: 'Every 15 minutes', short: '15m' },
  { seconds: 1800, label: 'Every 30 minutes', short: '30m' },
];

function loadHiddenColumns(): ColumnId[] {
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

function saveHiddenColumns(cols: ColumnId[]) {
  try {
    localStorage.setItem('skycurrent.hiddenColumns', JSON.stringify(cols));
  } catch {
    // ignore storage quota errors
  }
}

function loadSortFavoritesFirst(): boolean {
  try {
    return localStorage.getItem('skycurrent.sortFavoritesFirst') === 'true';
  } catch {
    return false;
  }
}

function saveSortFavoritesFirst(val: boolean) {
  try {
    localStorage.setItem('skycurrent.sortFavoritesFirst', val ? 'true' : 'false');
  } catch {
    // ignore
  }
}

interface AppState {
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
  filterMode: FilterMode;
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
  moreMenuOpen: boolean;
  launchMenuOpen: boolean;
  settingsOpen: boolean;
  customDialogOpen: boolean;
  customError: string;
  customBusy: boolean;
}

const RESOLVER_IPS: Record<string, { addr: string; dohFriendly?: boolean }> = {
  'Google DNS': { addr: '8.8.8.8', dohFriendly: true },
  Cloudflare: { addr: '1.1.1.1', dohFriendly: true },
  Quad9: { addr: '9.9.9.9', dohFriendly: true },
  OpenDNS: { addr: '208.67.222.222', dohFriendly: true },
  Level3: { addr: '4.2.2.1' },
  AdGuard: { addr: '94.140.14.14', dohFriendly: true },
  ControlD: { addr: '76.76.2.0', dohFriendly: true },
  Quad101: { addr: '101.101.101.101' },
  CleanBrowsing: { addr: '185.228.168.9', dohFriendly: true },
  Verisign: { addr: '64.6.64.6' },
};

const BROWSER_FALLBACK_ICONS: Record<string, string> = {
  vivaldi: vivaldiSvg,
  chrome: chromeSvg,
  iron: ironSvg,
  edge: edgeSvg,
  brave: braveSvg,
  chromium: chromiumSvg,
};

function getBrowserIconUrl(browser: main.BrowserInfo): string {
  if (browser.iconDataUrl) return browser.iconDataUrl;
  return BROWSER_FALLBACK_ICONS[browser.id] ?? '';
}

const ICONS = {
  refresh: `<svg class="ico" viewBox="0 0 24 24"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>`,
  plus: `<svg class="ico" viewBox="0 0 24 24"><line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/></svg>`,
  settings: `<svg class="ico" viewBox="0 0 24 24"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.604.852.997 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg>`,
  panelRight: `<svg class="ico" viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="16" rx="2"/><line x1="15" y1="4" x2="15" y2="20"/></svg>`,
  pulse: `<svg class="ico" viewBox="0 0 24 24"><polyline points="22 12 18 12 15 21 9 3 6 12 2 12"/></svg>`,
  more: `<svg class="ico" viewBox="0 0 24 24"><circle cx="5" cy="12" r="1.4" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.4" fill="currentColor" stroke="none"/><circle cx="19" cy="12" r="1.4" fill="currentColor" stroke="none"/></svg>`,
  launch: `<svg class="ico" viewBox="0 0 24 24"><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/><polyline points="15 3 21 3 21 9"/><line x1="10" y1="14" x2="21" y2="3"/></svg>`,
  copy: `<svg class="ico" viewBox="0 0 24 24"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>`,
  pin: `<svg class="ico" viewBox="0 0 24 24"><path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/></svg>`,
  chevronDown: `<svg class="ico ico-sm" viewBox="0 0 24 24"><polyline points="6 9 12 15 18 9"/></svg>`,
  chevronUp: `<svg class="ico ico-sm" viewBox="0 0 24 24"><polyline points="18 15 12 9 6 15"/></svg>`,
  x: `<svg class="ico" viewBox="0 0 24 24"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>`,
  warn: `<svg class="ico" viewBox="0 0 24 24"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>`,
  trash: `<svg class="ico" viewBox="0 0 24 24"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/><path d="M10 11v6"/><path d="M14 11v6"/><path d="M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2"/></svg>`,
  reset: `<svg class="ico" viewBox="0 0 24 24"><polyline points="9 14 4 9 9 4"/><path d="M20 20v-7a4 4 0 0 0-4-4H4"/></svg>`,
  star: `<svg class="ico" viewBox="0 0 24 24"><polygon points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/></svg>`,
  starFilled: `<svg class="ico" viewBox="0 0 24 24"><polygon fill="currentColor" points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/></svg>`,
  check: `<svg class="ico ico-sm" viewBox="0 0 24 24"><polyline points="20 6 9 17 4 12"/></svg>`,
};

const state: AppState = {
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
  filterMode: 'all',
  inspectorOpen: false, // Starts closed on launch, matching macOS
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
  moreMenuOpen: false,
  launchMenuOpen: false,
  settingsOpen: false,
  customDialogOpen: false,
  customError: '',
  customBusy: false,
};

let statusTimer: number | undefined;

function setStatus(text: string, tone: 'neutral' | 'good' | 'bad' = 'neutral', autoResetMs = 0) {
  state.statusText = text;
  state.statusTone = tone;
  if (statusTimer) {
    window.clearTimeout(statusTimer);
    statusTimer = undefined;
  }
  renderStatusStrip();
  if (autoResetMs > 0) {
    statusTimer = window.setTimeout(() => {
      state.statusText = '';
      state.statusTone = 'neutral';
      renderStatusStrip();
    }, autoResetMs);
  }
}

function applyWindowsAccentColor(hex: string) {
  if (!hex || !/^#[0-9a-fA-F]{6}$/.test(hex)) return;
  const r = parseInt(hex.slice(1, 3), 16) / 255;
  const g = parseInt(hex.slice(3, 5), 16) / 255;
  const b = parseInt(hex.slice(5, 7), 16) / 255;

  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  let h = 0;
  let s = 0;
  const l = (max + min) / 2;
  if (max !== min) {
    const d = max - min;
    s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
    switch (max) {
      case r: h = (g - b) / d + (g < b ? 6 : 0); break;
      case g: h = (b - r) / d + 2; break;
      case b: h = (r - g) / d + 4; break;
    }
    h *= 60;
  }

  const isDark = window.matchMedia('(prefers-color-scheme: dark)').matches;
  const targetL = isDark ? Math.max(l, 0.65) : Math.min(l, 0.40);
  const hoverL = isDark ? Math.max(targetL - 0.05, 0.52) : Math.min(targetL + 0.06, 0.48);
  const activeL = isDark ? Math.max(targetL - 0.1, 0.46) : Math.min(targetL + 0.11, 0.54);

  const hslToHex = (hue: number, sat: number, lig: number) => {
    const c = (1 - Math.abs(2 * lig - 1)) * sat;
    const x = c * (1 - Math.abs(((hue / 60) % 2) - 1));
    const m = lig - c / 2;
    let r1 = 0, g1 = 0, b1 = 0;
    if (hue < 60) [r1, g1, b1] = [c, x, 0];
    else if (hue < 120) [r1, g1, b1] = [x, c, 0];
    else if (hue < 180) [r1, g1, b1] = [0, c, x];
    else if (hue < 240) [r1, g1, b1] = [0, x, c];
    else if (hue < 300) [r1, g1, b1] = [x, 0, c];
    else [r1, g1, b1] = [c, 0, x];
    const toByte = (v: number) => Math.round(Math.max(0, Math.min(255, (v + m) * 255)));
    const rr = toByte(r1), gg = toByte(g1), bb = toByte(b1);
    return {
      hex: `#${rr.toString(16).padStart(2, '0')}${gg.toString(16).padStart(2, '0')}${bb.toString(16).padStart(2, '0')}`,
      r: rr,
      g: gg,
      b: bb,
    };
  };

  const base = hslToHex(h, s, targetL);
  const hover = hslToHex(h, s, hoverL);
  const active = hslToHex(h, s, activeL);
  const luminance = (0.299 * base.r + 0.587 * base.g + 0.114 * base.b) / 255;

  const root = document.documentElement.style;
  root.setProperty('--accent', base.hex);
  root.setProperty('--accent-hover', hover.hex);
  root.setProperty('--accent-active', active.hex);
  root.setProperty('--accent-text', luminance > 0.58 ? '#000000' : '#ffffff');
  root.setProperty('--accent-soft', `rgba(${base.r}, ${base.g}, ${base.b}, ${isDark ? 0.16 : 0.12})`);
  root.setProperty('--accent-divider', luminance > 0.58 ? 'rgba(0, 0, 0, 0.18)' : 'rgba(255, 255, 255, 0.22)');
}

function escapeHtml(str: string): string {
  return str
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function fmtMs(v: number | undefined | null): string {
  if (!v || v <= 0) return '—';
  return `${v.toFixed(1)} ms`;
}

function fmtDelta(v: number | undefined | null): string {
  if (v === undefined || v === null || Number.isNaN(v)) return '—';
  const sign = v > 0 ? '+' : '−';
  return `${sign}${Math.abs(v).toFixed(1)} ms`;
}

function subnetPrefix(ip: string): string {
  const parts = ip.split('.');
  return parts.length === 4 ? `${parts[0]}.${parts[1]}.${parts[2]}` : ip;
}

function isFavoriteIP(ip: string): boolean {
  return state.favoriteIPs.includes(ip);
}

function isColumnVisible(id: ColumnId): boolean {
  if (id === 'ip') return true;
  return !state.hiddenColumns.includes(id);
}

function getVisibleColumns(): ColumnDef[] {
  return TABLE_COLUMNS.filter((c) => isColumnVisible(c.id));
}

function primaryResolverLabel(r: main.ProbeResult): string {
  const sources = (r.sources ?? []).filter((s) => !s.startsWith('DoH '));
  const displaySources = sources.length > 0 ? sources : (r.sources ?? []);
  if (displaySources.length === 0) return '—';
  if (displaySources.length === 1) return displaySources[0];
  const two = `${displaySources[0]}, ${displaySources[1]}`;
  return two.length <= 18 && displaySources.length === 2
    ? two
    : `${displaySources[0]} +${displaySources.length - 1}`;
}

function sortByMetric(list: main.ProbeResult[]): main.ProbeResult[] {
  const baseMs = state.baseline?.ttfbMs ?? 0;

  const cmpMetric = (a: main.ProbeResult, b: main.ProbeResult): number => {
    if (state.sortKey === 'favorite') {
      const favA = isFavoriteIP(a.ip) ? 0 : 1;
      const favB = isFavoriteIP(b.ip) ? 0 : 1;
      if (favA !== favB) return state.sortAsc ? favA - favB : favB - favA;
      const errA = Boolean(a.error);
      const errB = Boolean(b.error);
      if (errA !== errB) return errA ? 1 : -1;
      return a.originTtfbMs - b.originTtfbMs;
    }

    if (state.sortKey === 'ip') {
      const diff = a.ip.localeCompare(b.ip);
      return state.sortAsc ? diff : -diff;
    }

    if (state.sortKey === 'location') {
      const diff = (a.location || 'zzz').localeCompare(b.location || 'zzz');
      if (diff !== 0) return state.sortAsc ? diff : -diff;
      return a.originTtfbMs - b.originTtfbMs;
    }

    if (state.sortKey === 'resolver') {
      const diff = primaryResolverLabel(a).localeCompare(primaryResolverLabel(b));
      if (diff !== 0) return state.sortAsc ? diff : -diff;
      return a.originTtfbMs - b.originTtfbMs;
    }

    const errA = Boolean(a.error);
    const errB = Boolean(b.error);
    if (errA !== errB) return errA ? 1 : -1;
    const valFor = (r: main.ProbeResult): number => {
      if (state.sortKey === 'edgePingMs') return r.edgePingMs;
      if (state.sortKey === 'delta') return baseMs > 0 ? r.originTtfbMs - baseMs : r.originTtfbMs;
      return r.originTtfbMs;
    };
    const diff = valFor(a) - valFor(b);
    if (diff !== 0) return state.sortAsc ? diff : -diff;
    return a.originTtfbMs - b.originTtfbMs;
  };

  return [...list].sort((a, b) => {
    if (state.sortFavoritesFirst && state.sortKey !== 'favorite') {
      const favA = isFavoriteIP(a.ip) ? 0 : 1;
      const favB = isFavoriteIP(b.ip) ? 0 : 1;
      if (favA !== favB) return favA - favB;
    }
    return cmpMetric(a, b);
  });
}

function getVisibleResults(): main.ProbeResult[] {
  const sorted = sortByMetric(state.results);
  if (state.filterMode === 'all') return sorted;

  const seen = new Set<string>();
  const pinnedIP = state.env?.pinnedIp ?? '';
  const kept: main.ProbeResult[] = [];
  for (const r of sorted) {
    const key = subnetPrefix(r.ip);
    if (
      !seen.has(key) ||
      r.ip === pinnedIP ||
      isFavoriteIP(r.ip) ||
      activeBrowsersForIP(r.ip).length > 0
    ) {
      seen.add(key);
      kept.push(r);
    }
  }
  return kept;
}

function latencyClass(originMs: number, baselineMs: number): 'fast' | 'normal' | 'slow' {
  if (!originMs) return 'slow';
  if (baselineMs > 0) {
    const overhead = originMs - baselineMs;
    if (overhead <= 30) return 'fast';
    if (overhead <= 80) return 'normal';
    return 'slow';
  }
  if (originMs <= 145) return 'fast';
  if (originMs <= 200) return 'normal';
  return 'slow';
}

function getBestResult(): main.ProbeResult | null {
  const valid = state.results.filter((r) => !r.error && r.originTtfbMs > 0);
  if (valid.length === 0) return null;
  return valid.reduce((best, r) => (r.originTtfbMs < best.originTtfbMs ? r : best), valid[0]);
}

function getCurrentResult(): main.ProbeResult | null {
  const currents = state.results.filter((r) => r.isCurrent && !r.error && r.originTtfbMs > 0);
  if (currents.length > 0) {
    return currents.reduce((best, r) => (r.originTtfbMs < best.originTtfbMs ? r : best), currents[0]);
  }
  return state.results.find((r) => r.isCurrent) ?? null;
}

function getSelectedResult(): main.ProbeResult | null {
  if (!state.selectedIP) return null;
  return state.results.find((r) => r.ip === state.selectedIP) ?? null;
}

function getDefaultBrowser(): main.BrowserInfo | null {
  const browsers = state.env?.browsers ?? [];
  if (browsers.length === 0) return null;
  return browsers.find((b) => b.id === state.defaultBrowserId) ?? browsers[0];
}

function activeBrowsersForIP(ip: string): main.BrowserInfo[] {
  return state.activeRoutes
    .filter((r) => r.ip === ip && r.browser)
    .map((r) => r.browser);
}

function renderDetailsCard(sel: main.ProbeResult): string {
  const rows: { label: string; value: string; mono?: boolean }[] = [];

  if (sel.location) {
    rows.push({ label: 'Location', value: sel.location });
  }

  rows.push({ label: 'Subnet', value: `${subnetPrefix(sel.ip)}.0/24`, mono: true });

  const dnsSources = (sel.sources ?? []).filter(
    (s) => s !== 'Hosts Pin' && s !== 'Active Browser' && s !== 'Custom' && s !== 'Favorite'
  );
  let dnsValue = '—';
  if (dnsSources.length > 0) {
    const formatted = dnsSources.slice(0, 3).map((name) => {
      const addr = RESOLVER_IPS[name]?.addr;
      return addr ? `${name} (${addr})` : name;
    });
    const extra = dnsSources.length > 3 ? ` +${dnsSources.length - 3}` : '';
    dnsValue = formatted.join(', ') + extra;
  } else if (
    (sel.sources ?? []).includes('Active Browser') ||
    (sel.sources ?? []).includes('Favorite')
  ) {
    dnsValue = 'Not in DNS scan';
  } else if ((sel.sources ?? []).includes('Custom')) {
    dnsValue = 'Custom';
  }
  rows.push({ label: 'DNS', value: dnsValue });

  const activeTags: string[] = [];
  if (isFavoriteIP(sel.ip)) activeTags.push('Favorite');
  if (sel.isCurrent) activeTags.push('System DNS');
  if (state.env?.pinnedIp === sel.ip) activeTags.push('Hosts Pin');
  const activeNames = activeBrowsersForIP(sel.ip).map((b) => b.name);
  if (activeNames.length > 0) activeTags.push(activeNames.join(', '));
  if (activeTags.length > 0) {
    rows.push({ label: 'Active via', value: activeTags.join(' · ') });
  }

  if (sel.tlsMs > 0) {
    rows.push({ label: 'TLS', value: `${sel.tlsMs.toFixed(1)} ms`, mono: true });
  }

  return `
    <div class="details-card">
      ${rows
        .map(
          (r) => `
          <div class="detail-row">
            <span class="detail-label">${escapeHtml(r.label)}</span>
            <span class="detail-value ${r.mono ? 'mono' : ''}">${escapeHtml(r.value)}</span>
          </div>
        `
        )
        .join('')}
    </div>
  `;
}

function renderStaticChart(samples: number[], baselineMs: number, isFast: boolean): string {
  if (!samples || samples.length === 0) {
    return `<div class="section-cap"><span>No warm samples</span></div>`;
  }
  const minVal = Math.min(...samples);
  const maxVal = Math.max(...samples);
  const med = [...samples].sort((a, b) => a - b)[Math.floor(samples.length / 2)];
  const jitter = maxVal - minVal;

  const domainMin = Math.max(0, Math.min(minVal, baselineMs || minVal) * 0.85);
  const domainMax = Math.max(maxVal * 1.08, domainMin + 30);
  const w = 280;
  const h = 52;
  const padX = 16;
  const padY = 8;

  const yFor = (v: number) => {
    const ratio = (v - domainMin) / (domainMax - domainMin);
    return h - padY - ratio * (h - padY * 2);
  };

  const baseLineY = baselineMs > 0 ? yFor(baselineMs) : null;
  const step = samples.length > 1 ? (w - padX * 2) / (samples.length - 1) : 0;
  const strokeColor = isFast ? 'var(--good-accent)' : 'var(--accent)';

  const points = samples.map((s, idx) => ({
    x: samples.length === 1 ? w / 2 : padX + idx * step,
    y: yFor(s),
  }));

  const polyline = points.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');

  return `
    <div class="section-cap">
      <span>Warm samples (${samples.length})</span>
      <strong>±${jitter.toFixed(1)} ms jitter</strong>
    </div>
    <svg class="spark-svg" viewBox="0 0 ${w} ${h}" preserveAspectRatio="none">
      ${
        baseLineY !== null && baseLineY >= 2 && baseLineY <= h - 2
          ? `<line x1="0" y1="${baseLineY.toFixed(1)}" x2="${w}" y2="${baseLineY.toFixed(1)}" stroke="var(--stroke-divider)" stroke-dasharray="3 3" stroke-width="1" />`
          : ''
      }
      ${
        points.length > 1
          ? `<polyline fill="none" stroke="${strokeColor}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" opacity="0.75" points="${polyline}" />`
          : ''
      }
      ${points
        .map(
          (p) =>
            `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="3.4" fill="${strokeColor}" />`
        )
        .join('')}
    </svg>
    <div class="chart-stats">
      <span>Min <strong>${minVal.toFixed(0)} ms</strong></span>
      <span>Med <strong>${med.toFixed(0)} ms</strong></span>
      <span>Max <strong>${maxVal.toFixed(0)} ms</strong></span>
    </div>
  `;
}

function renderLiveSparkline(samples: LiveSample[], baselineMs: number): string {
  const valid = samples.filter((s) => !s.error && s.ttfbMs > 0);
  if (valid.length === 0) {
    return `
      <div class="section-cap">
        <span style="display:inline-flex;align-items:center;gap:6px;"><span class="live-dot"></span>Live monitor · 1.5s</span>
        <strong>Connecting…</strong>
      </div>
      <svg class="spark-svg" viewBox="0 0 280 52"></svg>
      <div class="chart-stats"><span>Warming HTTP/2 stream…</span><span></span></div>
    `;
  }

  const values = valid.map((s) => s.ttfbMs);
  const latest = values[values.length - 1];
  const minVal = Math.min(...values);
  const maxVal = Math.max(...values);
  const avgVal = values.reduce((a, b) => a + b, 0) / values.length;

  const domainMin = Math.max(0, Math.min(minVal, baselineMs || minVal) * 0.85);
  const domainMax = Math.max(maxVal * 1.1, domainMin + 25);
  const w = 280;
  const h = 52;
  const padX = 6;
  const padY = 6;

  const yFor = (v: number) => {
    const ratio = (v - domainMin) / (domainMax - domainMin);
    return h - padY - ratio * (h - padY * 2);
  };

  const maxSlots = 24;
  const step = (w - padX * 2) / (maxSlots - 1);
  const startSlot = Math.max(0, maxSlots - values.length);

  const pts = values.map((v, i) => ({
    x: padX + (startSlot + i) * step,
    y: yFor(v),
  }));

  const linePts = pts.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');
  const areaPath =
    pts.length > 1
      ? `M ${pts[0].x.toFixed(1)} ${h} L ${pts.map((p) => `${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join(' L ')} L ${pts[pts.length - 1].x.toFixed(1)} ${h} Z`
      : '';

  const last = pts[pts.length - 1];
  const baseLineY = baselineMs > 0 ? yFor(baselineMs) : null;

  return `
    <div class="section-cap">
      <span style="display:inline-flex;align-items:center;gap:6px;"><span class="live-dot"></span>Live monitor · ${valid.length} pings</span>
      <strong>${latest.toFixed(1)} ms</strong>
    </div>
    <svg class="spark-svg" viewBox="0 0 ${w} ${h}" preserveAspectRatio="none">
      ${
        baseLineY !== null && baseLineY >= 2 && baseLineY <= h - 2
          ? `<line x1="0" y1="${baseLineY.toFixed(1)}" x2="${w}" y2="${baseLineY.toFixed(1)}" stroke="var(--stroke-divider)" stroke-dasharray="3 3" stroke-width="1" />`
          : ''
      }
      ${areaPath ? `<path d="${areaPath}" fill="var(--good-soft)" />` : ''}
      ${
        pts.length > 1
          ? `<polyline fill="none" stroke="var(--good-accent)" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" points="${linePts}" />`
          : ''
      }
      <circle cx="${last.x.toFixed(1)}" cy="${last.y.toFixed(1)}" r="3.6" fill="var(--good-accent)" />
    </svg>
    <div class="chart-stats">
      <span>Min <strong>${minVal.toFixed(0)} ms</strong></span>
      <span>Avg <strong>${avgVal.toFixed(0)} ms</strong></span>
      <span>Max <strong>${maxVal.toFixed(0)} ms</strong></span>
    </div>
  `;
}

function mountShell() {
  const root = document.getElementById('app');
  if (!root) return;

  root.innerHTML = `
    <div class="app-shell">
      <header class="command-bar">
        <div class="cmd-left">
          <div class="baseline-caption" id="baseline-caption">game.granbluefantasy.jp</div>
        </div>
        <div class="cmd-center">
          <div class="fluent-segmented" role="tablist" aria-label="Filter PoPs">
            <button class="fluent-seg-btn active" id="seg-all" type="button" role="tab">All PoPs</button>
            <button class="fluent-seg-btn" id="seg-clusters" type="button" role="tab">Best per /24</button>
          </div>
        </div>
        <div class="cmd-right">
          <button class="cmd-btn icon-only" id="custom-ip-btn" type="button" title="Test custom Akamai edge IP (Ctrl+Shift+I)">
            ${ICONS.plus}
          </button>
          <button class="cmd-btn standard" id="scan-btn" type="button" title="Scan Akamai PoPs (Ctrl+R)">
            ${ICONS.refresh}<span>Scan</span>
          </button>
          <button class="cmd-btn icon-only" id="settings-btn" type="button" title="Settings (Ctrl+,)">
            ${ICONS.settings}
          </button>
          <span class="cmd-divider" aria-hidden="true"></span>
          <button class="cmd-btn icon-only" id="toggle-inspector-btn" type="button" title="Show Inspector (Ctrl+I)">
            ${ICONS.panelRight}
          </button>
        </div>
      </header>

      <main class="workspace">
        <div class="main-column">
          <section class="table-card">
            <div class="scan-progress"><div class="scan-progress-fill" id="scan-progress-fill"></div></div>
            <div class="table-scroll">
              <table class="fluent-table">
                <colgroup id="table-colgroup"></colgroup>
                <thead id="table-head"></thead>
                <tbody id="pop-tbody"></tbody>
              </table>
            </div>
          </section>

          <footer class="status-strip">
            <div class="verdict-chip">
              <span class="verdict-text" id="verdict-line">Comparing Akamai edge routes to AWS Japan…</span>
            </div>
            <div class="status-pills" id="status-pills"></div>
          </footer>
        </div>

        <aside class="inspector-pane collapsed" id="inspector-pane" aria-label="Edge Inspector"></aside>
      </main>
    </div>

    <!-- Custom IP ContentDialog -->
    <div class="dialog-backdrop" id="custom-dialog-backdrop">
      <form class="content-dialog" id="custom-ip-form" role="dialog" aria-modal="true" aria-labelledby="custom-dialog-title">
        <div class="dialog-body">
          <h2 class="dialog-title" id="custom-dialog-title">Test Custom Akamai Edge IP</h2>
          <p class="dialog-desc">Enter an IPv4 Akamai edge address to benchmark its warm RTT to AWS Japan.</p>
          <input
            class="fluent-input"
            id="custom-ip-input"
            type="text"
            placeholder="23.214.22.228"
            autocomplete="off"
            spellcheck="false"
          />
          <div class="dialog-error" id="custom-ip-error" style="display:none;"></div>
        </div>
        <div class="dialog-footer">
          <button class="fluent-btn accent" id="custom-ip-submit" type="submit">Probe IP</button>
          <button class="fluent-btn" id="custom-ip-cancel" type="button">Cancel</button>
        </div>
      </form>
    </div>

    <!-- Settings ContentDialog -->
    <div class="dialog-backdrop" id="settings-dialog-backdrop">
      <div class="content-dialog" role="dialog" aria-modal="true" aria-labelledby="settings-dialog-title">
        <div class="dialog-body" id="settings-dialog-body"></div>
        <div class="dialog-footer">
          <button class="fluent-btn accent" id="settings-close-btn" type="button">Done</button>
        </div>
      </div>
    </div>

    <!-- Floating Context Menu (columns, refresh auto-interval, row actions) -->
    <div class="ctx-menu" id="ctx-menu" role="menu"></div>
  `;

  document.getElementById('scan-btn')?.addEventListener('click', () => {
    void triggerScan();
  });

  document.getElementById('scan-btn')?.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    e.stopPropagation();
    openAutoRefreshContextMenu(e.clientX, e.clientY);
  });

  document.getElementById('custom-ip-btn')?.addEventListener('click', () => {
    openCustomDialog();
  });

  document.getElementById('settings-btn')?.addEventListener('click', () => {
    openSettingsDialog();
  });

  document.getElementById('toggle-inspector-btn')?.addEventListener('click', () => {
    toggleInspector();
  });

  document.getElementById('seg-all')?.addEventListener('click', () => {
    if (state.filterMode !== 'all') {
      state.filterMode = 'all';
      renderFilterButtons();
      renderTable();
    }
  });

  document.getElementById('seg-clusters')?.addEventListener('click', () => {
    if (state.filterMode !== 'clusters') {
      state.filterMode = 'clusters';
      renderFilterButtons();
      renderTable();
    }
  });

  document.getElementById('custom-ip-cancel')?.addEventListener('click', () => {
    closeCustomDialog();
  });

  document.getElementById('custom-dialog-backdrop')?.addEventListener('click', (e) => {
    if (e.target === e.currentTarget) closeCustomDialog();
  });

  document.getElementById('custom-ip-form')?.addEventListener('submit', (e) => {
    e.preventDefault();
    void handleAddCustomIP();
  });

  document.getElementById('settings-close-btn')?.addEventListener('click', () => {
    closeSettingsDialog();
  });

  document.getElementById('settings-dialog-backdrop')?.addEventListener('click', (e) => {
    if (e.target === e.currentTarget) closeSettingsDialog();
  });

  // Close flyouts & context menus when clicking outside
  document.addEventListener('click', (e) => {
    const target = e.target as HTMLElement | null;
    if (!target?.closest('#ctx-menu')) {
      closeContextMenu();
    }
    if (state.moreMenuOpen && !target?.closest('#more-menu-wrap')) {
      state.moreMenuOpen = false;
      document.getElementById('more-flyout')?.classList.remove('open');
    }
    if (state.launchMenuOpen && !target?.closest('#split-launch-wrap')) {
      state.launchMenuOpen = false;
      document.getElementById('launch-flyout')?.classList.remove('open');
    }
  });

  window.addEventListener('blur', () => closeContextMenu());
  window.addEventListener('resize', () => closeContextMenu());

  window.addEventListener('keydown', (e) => {
    const isMod = state.env?.platform === 'darwin' ? e.metaKey : e.ctrlKey;
    const key = e.key.toLowerCase();

    if (e.key === 'Escape') {
      if (state.customDialogOpen) {
        closeCustomDialog();
        return;
      }
      if (state.settingsOpen) {
        closeSettingsDialog();
        return;
      }
      if (state.moreMenuOpen || state.launchMenuOpen) {
        state.moreMenuOpen = false;
        state.launchMenuOpen = false;
        document.getElementById('more-flyout')?.classList.remove('open');
        document.getElementById('launch-flyout')?.classList.remove('open');
      }
      return;
    }

    if ((isMod && key === 'r') || e.key === 'F5') {
      e.preventDefault();
      void triggerScan();
      return;
    }

    if (isMod && e.key === ',') {
      e.preventDefault();
      openSettingsDialog();
      return;
    }

    if (isMod && e.shiftKey && key === 'i') {
      e.preventDefault();
      openCustomDialog();
      return;
    }

    if (isMod && !e.shiftKey && key === 'i') {
      e.preventDefault();
      toggleInspector();
      return;
    }

    if (isMod && key === 'q') {
      e.preventDefault();
      void QuitApp();
      return;
    }

    if (isMod && key === 'l') {
      e.preventDefault();
      const sel = getSelectedResult();
      if (sel) {
        if (!state.inspectorOpen) {
          state.inspectorOpen = true;
          renderCommandBar();
        }
        void handleToggleLive(sel.ip);
      }
      return;
    }

    if (state.customDialogOpen || state.settingsOpen) return;
    const activeTag = document.activeElement?.tagName;
    if (activeTag === 'INPUT' || activeTag === 'SELECT' || activeTag === 'TEXTAREA') return;

    if (e.key === 'Enter' && state.selectedIP && !state.inspectorOpen) {
      e.preventDefault();
      state.inspectorOpen = true;
      renderCommandBar();
      renderInspector();
      return;
    }

    if (e.key === 'ArrowDown' || e.key === 'j' || e.key === 'ArrowUp' || e.key === 'k') {
      const rows = getVisibleResults();
      if (rows.length === 0) return;
      e.preventDefault();
      const idx = rows.findIndex((r) => r.ip === state.selectedIP);
      const delta = e.key === 'ArrowDown' || e.key === 'j' ? 1 : -1;
      const nextIdx = Math.max(0, Math.min(rows.length - 1, idx === -1 ? 0 : idx + delta));
      void selectRow(rows[nextIdx].ip);
      document
        .querySelector(`tr[data-ip="${CSS.escape(rows[nextIdx].ip)}"]`)
        ?.scrollIntoView({ block: 'nearest' });
    }
  });
}

function toggleInspector() {
  state.inspectorOpen = !state.inspectorOpen;
  state.moreMenuOpen = false;
  state.launchMenuOpen = false;
  renderCommandBar();
  renderInspector();
}

function openCustomDialog() {
  state.customDialogOpen = true;
  state.customError = '';
  renderCustomDialog();
  const input = document.getElementById('custom-ip-input') as HTMLInputElement | null;
  if (input) {
    input.focus();
    input.select();
  }
}

function closeCustomDialog() {
  state.customDialogOpen = false;
  state.customError = '';
  renderCustomDialog();
}

function openSettingsDialog() {
  state.settingsOpen = true;
  state.moreMenuOpen = false;
  state.launchMenuOpen = false;
  renderSettingsDialog();
}

function closeSettingsDialog() {
  state.settingsOpen = false;
  renderSettingsDialog();
}

async function selectRow(ip: string, openInspector = false) {
  const changed = ip !== state.selectedIP;
  state.selectedIP = ip;
  state.userPickedIP = true;
  if (openInspector && !state.inspectorOpen) {
    state.inspectorOpen = true;
    renderCommandBar();
  }
  if (changed && state.liveActive) {
    state.liveSamples = [];
    state.liveIP = ip;
    try {
      await StartLiveMonitor(ip);
    } catch {
      state.liveActive = false;
      state.liveIP = null;
    }
  }
  state.moreMenuOpen = false;
  state.launchMenuOpen = false;
  renderTable();
  renderInspector();
}

function renderAll() {
  renderCommandBar();
  renderFilterButtons();
  renderProgress();
  renderTableHead();
  renderTable();
  renderStatusStrip();
  renderInspector();
  renderSettingsDialog();
  renderCustomDialog();
}

function renderCommandBar() {
  const cap = document.getElementById('baseline-caption');
  if (cap) {
    const b = state.baseline;
    const host = state.env?.targetHost ?? 'game.granbluefantasy.jp';
    if (b?.error) {
      cap.innerHTML = `AWS Tokyo <strong>Error</strong> <span class="baseline-dot">·</span> ${escapeHtml(host)}`;
    } else if (b?.ttfbMs) {
      cap.innerHTML = `AWS Tokyo <strong>${fmtMs(b.ttfbMs)}</strong> <span class="baseline-dot">·</span> ${escapeHtml(host)}`;
      cap.title = `Direct floor to dynamodb.ap-northeast-1.amazonaws.com (TCP ${b.tcpMs.toFixed(1)} ms)`;
    } else {
      cap.textContent = host;
    }
  }

  const scanBtn = document.getElementById('scan-btn') as HTMLButtonElement | null;
  if (scanBtn) {
    scanBtn.disabled = state.scanning;
    const autoOpt = AUTO_REFRESH_OPTIONS.find((o) => o.seconds === state.autoRefreshSeconds);
    scanBtn.title = autoOpt?.short
      ? `Scan Akamai PoPs (Ctrl+R) · Auto-refresh every ${autoOpt.short} · Right-click to change`
      : 'Scan Akamai PoPs (Ctrl+R) · Right-click for auto-refresh';
    scanBtn.innerHTML = state.scanning
      ? `<span class="spinner"></span><span>Scanning</span>`
      : `${ICONS.refresh}<span>Scan</span>`;
  }

  const inspBtn = document.getElementById('toggle-inspector-btn');
  if (inspBtn) {
    inspBtn.classList.toggle('toggled', state.inspectorOpen);
    inspBtn.title = state.inspectorOpen ? 'Hide Inspector (Ctrl+I)' : 'Show Inspector (Ctrl+I)';
  }
}

function renderFilterButtons() {
  document.getElementById('seg-all')?.classList.toggle('active', state.filterMode === 'all');
  document.getElementById('seg-clusters')?.classList.toggle('active', state.filterMode === 'clusters');
}

function renderProgress() {
  const fill = document.getElementById('scan-progress-fill');
  if (!fill) return;
  if (!state.scanning) {
    fill.classList.remove('active');
    fill.style.width = '0%';
    return;
  }
  fill.classList.add('active');
  if (state.progress.phase === 'discover' || state.progress.total === 0) {
    fill.style.width = '18%';
  } else {
    const pct = Math.min(100, Math.round(18 + (state.progress.completed / state.progress.total) * 82));
    fill.style.width = `${pct}%`;
  }
}

interface ContextMenuItem {
  type?: 'item' | 'separator' | 'header';
  label?: string;
  checked?: boolean;
  disabled?: boolean;
  danger?: boolean;
  onSelect?: () => void;
}

function closeContextMenu() {
  const menu = document.getElementById('ctx-menu');
  if (menu) {
    menu.classList.remove('open');
    menu.innerHTML = '';
  }
}

function showContextMenu(x: number, y: number, items: ContextMenuItem[]) {
  const menu = document.getElementById('ctx-menu');
  if (!menu) return;

  state.moreMenuOpen = false;
  state.launchMenuOpen = false;
  document.getElementById('more-flyout')?.classList.remove('open');
  document.getElementById('launch-flyout')?.classList.remove('open');

  menu.innerHTML = items
    .map((item, idx) => {
      if (item.type === 'separator') return `<div class="flyout-sep"></div>`;
      if (item.type === 'header') {
        return `<div class="ctx-menu-header">${escapeHtml(item.label ?? '')}</div>`;
      }
      return `
        <button
          class="flyout-item ${item.danger ? 'danger' : ''}"
          data-ctx-idx="${idx}"
          type="button"
          role="menuitem"
          ${item.disabled ? 'disabled' : ''}
        >
          <span class="ctx-check">${item.checked ? ICONS.check : ''}</span>
          <span>${escapeHtml(item.label ?? '')}</span>
        </button>
      `;
    })
    .join('');

  menu.classList.add('open');

  // Keep menu inside viewport bounds
  const rect = menu.getBoundingClientRect();
  const maxX = Math.max(8, window.innerWidth - rect.width - 8);
  const maxY = Math.max(8, window.innerHeight - rect.height - 8);
  menu.style.left = `${Math.min(x, maxX)}px`;
  menu.style.top = `${Math.min(y, maxY)}px`;

  menu.querySelectorAll<HTMLButtonElement>('[data-ctx-idx]').forEach((btn) => {
    btn.addEventListener('click', (e) => {
      e.stopPropagation();
      const idx = Number(btn.dataset.ctxIdx);
      const entry = items[idx];
      closeContextMenu();
      entry?.onSelect?.();
    });
  });
}

function openColumnsContextMenu(x: number, y: number) {
  const items: ContextMenuItem[] = [
    { type: 'header', label: 'Columns' },
    ...TABLE_COLUMNS.map((col) => ({
      label: col.label,
      checked: isColumnVisible(col.id),
      disabled: Boolean(col.alwaysVisible),
      onSelect: () => {
        if (col.alwaysVisible) return;
        if (state.hiddenColumns.includes(col.id)) {
          state.hiddenColumns = state.hiddenColumns.filter((c) => c !== col.id);
        } else {
          state.hiddenColumns = [...state.hiddenColumns, col.id];
        }
        saveHiddenColumns(state.hiddenColumns);
        renderTableHead();
        renderTable();
      },
    })),
    { type: 'separator' },
    {
      label: 'Show Favorites First',
      checked: state.sortFavoritesFirst,
      onSelect: () => {
        state.sortFavoritesFirst = !state.sortFavoritesFirst;
        saveSortFavoritesFirst(state.sortFavoritesFirst);
        renderTable();
        renderSettingsDialog();
      },
    },
    {
      label: 'Reset Columns',
      disabled: state.hiddenColumns.length === 0,
      onSelect: () => {
        state.hiddenColumns = [];
        saveHiddenColumns([]);
        renderTableHead();
        renderTable();
      },
    },
  ];
  showContextMenu(x, y, items);
}

function openAutoRefreshContextMenu(x: number, y: number) {
  const items: ContextMenuItem[] = [
    {
      label: state.scanning ? 'Scanning…' : 'Scan Now',
      disabled: state.scanning,
      onSelect: () => {
        void triggerScan();
      },
    },
    { type: 'separator' },
    { type: 'header', label: 'Auto-Refresh PoPs' },
    ...AUTO_REFRESH_OPTIONS.map((opt) => ({
      label: opt.label,
      checked: state.autoRefreshSeconds === opt.seconds,
      onSelect: () => {
        void handleSetAutoRefresh(opt.seconds);
      },
    })),
  ];
  showContextMenu(x, y, items);
}

function openRowContextMenu(x: number, y: number, ip: string) {
  const row = state.results.find((r) => r.ip === ip);
  if (!row) return;
  const fav = isFavoriteIP(ip);
  const pinned = (state.env?.pinnedIp ?? '') === ip;
  const defaultBrowser = getDefaultBrowser();
  const isLinux = state.env?.platform === 'linux';

  const items: ContextMenuItem[] = [
    {
      label: fav ? 'Remove from Favorites' : 'Add to Favorites',
      onSelect: () => {
        void handleToggleFavorite(ip);
      },
    },
    {
      label: 'Show Favorites First',
      checked: state.sortFavoritesFirst,
      onSelect: () => {
        state.sortFavoritesFirst = !state.sortFavoritesFirst;
        saveSortFavoritesFirst(state.sortFavoritesFirst);
        renderTable();
        renderSettingsDialog();
      },
    },
    { type: 'separator' },
  ];

  if (defaultBrowser) {
    items.push({
      label: `Launch in ${defaultBrowser.name}`,
      onSelect: () => {
        void selectRow(ip);
        void handleLaunchBrowser(defaultBrowser.id, ip);
      },
    });
  }

  items.push(
    {
      label: 'Retest 5×',
      disabled: state.scanning || Boolean(state.retestingIP),
      onSelect: () => {
        void selectRow(ip);
        void handleRetest(row);
      },
    },
    {
      label: 'Copy Launch Flag',
      onSelect: () => {
        void handleCopyFlag(ip);
      },
    },
    { type: 'separator' },
    {
      label: pinned
        ? isLinux
          ? 'Remove /etc/hosts Pin'
          : 'Remove Hosts Pin'
        : isLinux
          ? 'Pin to /etc/hosts…'
          : 'Pin to Hosts File…',
      danger: pinned,
      disabled: state.pinBusy,
      onSelect: () => {
        if (pinned) void handleUnpin();
        else void handlePin(ip);
      },
    }
  );

  showContextMenu(x, y, items);
}

function renderTableHead() {
  const thead = document.getElementById('table-head');
  const colgroup = document.getElementById('table-colgroup');
  if (!thead) return;

  const cols = getVisibleColumns();
  if (colgroup) {
    colgroup.innerHTML = cols.map((c) => `<col style="width: ${c.width}" />`).join('');
  }

  const sortArrow = (key: SortKey) => {
    if (state.sortKey !== key) return '';
    return state.sortAsc ? ICONS.chevronUp : ICONS.chevronDown;
  };

  thead.innerHTML = `
    <tr title="Right-click to show or hide columns">
      ${cols
        .map((c) => {
          const cls = c.align === 'right' ? 'num' : c.align === 'center' ? 'center' : '';
          return `
            <th class="${cls}">
              <button class="sort-btn ${state.sortKey === c.sortKey ? 'active' : ''}" data-sort="${c.sortKey}" type="button" title="${escapeHtml(c.label)}">
                ${escapeHtml(c.headerText)} ${sortArrow(c.sortKey)}
              </button>
            </th>
          `;
        })
        .join('')}
    </tr>
  `;

  thead.oncontextmenu = (e) => {
    e.preventDefault();
    e.stopPropagation();
    openColumnsContextMenu(e.clientX, e.clientY);
  };

  thead.querySelectorAll<HTMLButtonElement>('.sort-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      const key = btn.dataset.sort as SortKey;
      if (state.sortKey === key) {
        state.sortAsc = !state.sortAsc;
      } else {
        state.sortKey = key;
        state.sortAsc = true;
      }
      renderTableHead();
      renderTable();
    });
  });
}

function renderTable() {
  const tbody = document.getElementById('pop-tbody');
  if (!tbody) return;

  const visible = getVisibleResults();
  const cols = getVisibleColumns();
  const baseMs = state.baseline?.ttfbMs ?? 0;
  const best = getBestResult();
  const pinnedIP = state.env?.pinnedIp ?? '';
  const favColVisible = isColumnVisible('favorite');

  if (visible.length === 0) {
    if (state.scanning) {
      tbody.innerHTML = Array.from({ length: 6 })
        .map(
          (_, idx) => `
          <tr>
            ${cols
              .map((c) => {
                if (c.id === 'favorite') return `<td class="center"><span class="bone" style="width:14px"></span></td>`;
                if (c.id === 'ip') return `<td><span class="bone" style="width:${106 + (idx % 3) * 14}px"></span></td>`;
                if (c.align === 'right') return `<td class="num"><span class="bone" style="width:48px"></span></td>`;
                return `<td><span class="bone" style="width:${68 + (idx % 2) * 20}px"></span></td>`;
              })
              .join('')}
          </tr>
        `
        )
        .join('');
    } else {
      tbody.innerHTML = `
        <tr>
          <td colspan="${cols.length}" style="text-align:center; padding:56px 24px; height:auto; border-bottom:none;">
            <div style="font-weight:600; color:var(--text-primary); margin-bottom:4px;">No Akamai PoPs scanned yet</div>
            <div class="muted">Click Scan to compare Akamai edge routes to AWS Japan.</div>
          </td>
        </tr>
      `;
    }
    return;
  }

  tbody.innerHTML = visible
    .map((r) => {
      const isSelected = r.ip === state.selectedIP;
      const isBest = best?.ip === r.ip;
      const isPinned = pinnedIP !== '' && pinnedIP === r.ip;
      const isFav = isFavoriteIP(r.ip);
      const isRetesting = state.retestingIP === r.ip;
      const tier = latencyClass(r.originTtfbMs, baseMs);
      const deltaVal = baseMs > 0 && !r.error ? r.originTtfbMs - baseMs : null;

      const activeBrowsers = activeBrowsersForIP(r.ip);
      const browserIconsHtml =
        activeBrowsers.length > 0
          ? `<span class="row-browser-icons">${activeBrowsers
              .map((b) => {
                const icon = getBrowserIconUrl(b);
                return icon
                  ? `<img class="row-browser-icon" src="${escapeHtml(icon)}" alt="${escapeHtml(b.name)}" title="${escapeHtml(b.name)} is currently routed to ${escapeHtml(r.ip)}" />`
                  : '';
              })
              .join('')}</span>`
          : '';

      let badgeHtml = '';
      if (isPinned) badgeHtml = `<span class="fluent-badge pinned">Pinned</span>`;
      else if (isBest) badgeHtml = `<span class="fluent-badge best">Best</span>`;
      else if (r.isCurrent) badgeHtml = `<span class="fluent-badge current">System</span>`;

      const viaLabel = primaryResolverLabel(r);
      const deltaCls = deltaVal !== null && deltaVal >= 110 ? 'outlier' : '';

      const cellsHtml = cols
        .map((c) => {
          switch (c.id) {
            case 'ip':
              return `
                <td>
                  <div class="ip-cell">
                    ${isFav && !favColVisible ? `<span class="inline-fav-star" title="Favorite edge node">${ICONS.starFilled}</span>` : ''}
                    <span class="ip-mono">${escapeHtml(r.ip)}</span>
                    ${browserIconsHtml}
                    ${badgeHtml}
                  </div>
                </td>
              `;
            case 'favorite':
              return `
                <td class="center">
                  <button
                    class="fav-star-btn ${isFav ? 'active' : ''}"
                    data-fav-ip="${escapeHtml(r.ip)}"
                    type="button"
                    title="${isFav ? 'Remove from Favorites' : 'Add to Favorites'}"
                  >
                    ${isFav ? ICONS.starFilled : ICONS.star}
                  </button>
                </td>
              `;
            case 'location':
              return `<td><span class="via-text">${escapeHtml(r.location || '—')}</span></td>`;
            case 'resolver':
              return `<td><span class="via-text" title="${escapeHtml((r.sources ?? []).join(', '))}">${escapeHtml(viaLabel)}</span></td>`;
            case 'edge':
              return `<td class="num muted">${isRetesting ? '<span class="spinner"></span>' : r.error ? '—' : fmtMs(r.edgePingMs)}</td>`;
            case 'originTtfb':
              return `<td class="num">${
                r.error
                  ? `<span class="err-label" title="${escapeHtml(r.error)}">${escapeHtml(r.error)}</span>`
                  : `<span class="ttfb-val ${tier}">${fmtMs(r.originTtfbMs)}</span>`
              }</td>`;
            case 'vsTokyo':
              return `<td class="num"><span class="delta-val ${deltaCls}">${deltaVal !== null ? fmtDelta(deltaVal) : '—'}</span></td>`;
          }
        })
        .join('');

      return `<tr data-ip="${escapeHtml(r.ip)}" class="${isSelected ? 'selected' : ''} tier-${tier}">${cellsHtml}</tr>`;
    })
    .join('');

  tbody.querySelectorAll<HTMLButtonElement>('[data-fav-ip]').forEach((btn) => {
    btn.addEventListener('click', (e) => {
      e.stopPropagation();
      const ip = btn.dataset.favIp;
      if (ip) void handleToggleFavorite(ip);
    });
  });

  tbody.querySelectorAll<HTMLTableRowElement>('tr[data-ip]').forEach((row) => {
    row.addEventListener('click', () => {
      const ip = row.dataset.ip;
      if (ip) void selectRow(ip);
    });
    row.addEventListener('dblclick', () => {
      const ip = row.dataset.ip;
      if (ip) void selectRow(ip, true);
    });
    row.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      e.stopPropagation();
      const ip = row.dataset.ip;
      if (ip) openRowContextMenu(e.clientX, e.clientY, ip);
    });
  });
}

function renderStatusStrip() {
  const verdictEl = document.getElementById('verdict-line');
  if (verdictEl) {
    if (state.statusTone === 'bad' && state.statusText) {
      verdictEl.innerHTML = `<span class="bad">${escapeHtml(state.statusText)}</span>`;
    } else if (state.statusTone === 'good' && state.statusText) {
      verdictEl.innerHTML = `<span class="good">${escapeHtml(state.statusText)}</span>`;
    } else if (state.scanning && !getBestResult()) {
      verdictEl.textContent =
        state.progress.message || 'Measuring AWS Tokyo baseline and discovering Akamai PoPs…';
    } else {
      const baseMs = state.baseline?.ttfbMs ?? 0;
      const current = getCurrentResult();
      const best = getBestResult();

      if (best && current && !current.error) {
        const gain = current.originTtfbMs - best.originTtfbMs;
        if (best.ip !== current.ip && gain >= 8) {
          verdictEl.innerHTML = `<code>${escapeHtml(best.ip)}</code> is <span class="good">${gain.toFixed(0)} ms faster</span> than System DNS (${current.originTtfbMs.toFixed(0)} ms)`;
        } else {
          const over = baseMs > 0 ? current.originTtfbMs - baseMs : 0;
          verdictEl.innerHTML = `System DNS <strong>${current.originTtfbMs.toFixed(0)} ms</strong> is <span class="good">already optimal</span>${baseMs > 0 ? ` (+${over.toFixed(0)} ms over Tokyo)` : ''}`;
        }
      } else if (best) {
        verdictEl.innerHTML = `Fastest edge <code>${escapeHtml(best.ip)}</code> at <span class="good">${best.originTtfbMs.toFixed(1)} ms</span>`;
      } else {
        verdictEl.textContent = state.statusText || 'Ready';
      }
    }
  }

  const pillsEl = document.getElementById('status-pills');
  if (!pillsEl) return;

  const chunks: string[] = [];

  if (state.routeAlert) {
    const crit = state.routeAlert.severity === 'critical';
    chunks.push(`
      <button
        class="alert-pill ${crit ? 'critical' : ''}"
        id="route-alert-pill"
        type="button"
        title="${escapeHtml(state.routeAlert.message)}"
      >
        ${ICONS.warn}
        <span>${escapeHtml(state.routeAlert.message)}</span>
      </button>
    `);
  }

  if (state.activeRoutes.length > 0) {
    const first = state.activeRoutes[0];
    const iconUrl = getBrowserIconUrl(first.browser);
    const extra =
      state.activeRoutes.length > 1
        ? `<span class="extra-count">+${state.activeRoutes.length - 1}</span>`
        : '';
    chunks.push(`
      <button
        class="route-pill"
        id="active-route-pill"
        type="button"
        title="${escapeHtml(first.browser.name)} is routed to ${escapeHtml(first.ip)} — click to inspect"
      >
        ${iconUrl ? `<img class="row-browser-icon" src="${escapeHtml(iconUrl)}" alt="" />` : ''}
        <code>${escapeHtml(first.ip)}</code>
        ${extra}
      </button>
    `);
  }

  const pinned = state.env?.pinnedIp;
  if (pinned) {
    chunks.push(`
      <span class="pin-pill">
        <span>Pinned</span>
        <code>${escapeHtml(pinned)}</code>
        <button id="status-unpin-btn" type="button">Unpin</button>
      </span>
    `);
  }

  pillsEl.innerHTML = chunks.join('');

  document.getElementById('route-alert-pill')?.addEventListener('click', () => {
    if (state.routeAlert) {
      void selectRow(state.routeAlert.ip, true);
    }
  });

  document.getElementById('active-route-pill')?.addEventListener('click', () => {
    const first = state.activeRoutes[0];
    if (first) {
      void selectRow(first.ip, true);
    }
  });

  document.getElementById('status-unpin-btn')?.addEventListener('click', () => {
    void handleUnpin();
  });
}

function renderInspector() {
  const pane = document.getElementById('inspector-pane');
  if (!pane) return;

  pane.classList.toggle('collapsed', !state.inspectorOpen);
  if (!state.inspectorOpen) return;

  const sel = getSelectedResult();
  if (!sel) {
    pane.innerHTML = `
      <div class="inspector-header">
        <div class="inspector-title-group">
          <span class="inspector-ip">Inspector</span>
        </div>
      </div>
      <div class="inspector-empty">
        <strong>Select an Akamai edge</strong>
        <span>Inspect its route to AWS Tokyo, monitor live stability, or launch your browser routed to this PoP.</span>
      </div>
    `;
    return;
  }

  const baseMs = state.baseline?.ttfbMs ?? 0;
  const current = getCurrentResult();
  const best = getBestResult();
  const browsers = state.env?.browsers ?? [];
  const defaultBrowser = getDefaultBrowser();
  const pinnedIP = state.env?.pinnedIp ?? '';
  const isPinned = pinnedIP === sel.ip;
  const isRetesting = state.retestingIP === sel.ip;
  const tier = latencyClass(sel.originTtfbMs, baseMs);
  const isLive = state.liveActive && state.liveIP === sel.ip;

  let badge = '';
  if (isPinned) badge = `<span class="fluent-badge pinned">Pinned</span>`;
  else if (best?.ip === sel.ip) badge = `<span class="fluent-badge best">Best</span>`;
  else if (sel.isCurrent) badge = `<span class="fluent-badge current">System</span>`;

  const validLive = isLive ? state.liveSamples.filter((s) => !s.error && s.ttfbMs > 0) : [];
  const displayMs = validLive.length > 0 ? validLive[validLive.length - 1].ttfbMs : sel.originTtfbMs;

  let heroSubHtml = '';
  if (sel.error) {
    heroSubHtml = `<span class="err-label">${escapeHtml(sel.error)}</span>`;
  } else if (current && !current.error && sel.ip !== current.ip) {
    const diff = displayMs - current.originTtfbMs;
    heroSubHtml =
      diff <= -5
        ? `<span class="good">${fmtDelta(diff)} vs System DNS</span>`
        : `<span>${fmtDelta(diff)} vs System DNS</span>`;
  } else if (baseMs > 0) {
    heroSubHtml = `<span>${fmtDelta(displayMs - baseMs)} over AWS Tokyo</span>`;
  }

  const edgeMs = Math.max(0, sel.edgePingMs || 0);
  const originLegMs = Math.max(0, displayMs - edgeMs);
  const scaleMax = Math.max(displayMs, baseMs, 160) * 1.06;
  const edgePct = Math.min(100, Math.max(2, (edgeMs / scaleMax) * 100));
  const originPct = Math.min(100 - edgePct, Math.max(2, (originLegMs / scaleMax) * 100));
  const basePct = baseMs > 0 ? Math.min(98, (baseMs / scaleMax) * 100) : null;

  const chartHtml = isLive
    ? renderLiveSparkline(state.liveSamples, baseMs)
    : renderStaticChart(sel.samples ?? [], baseMs, tier === 'fast');

  const isCustomIP = state.customIPs.includes(sel.ip);
  const alertHere = state.routeAlert && state.routeAlert.ip === sel.ip ? state.routeAlert : null;

  const alertBannerHtml = alertHere
    ? `
      <div class="alert-banner ${alertHere.severity === 'critical' ? 'critical' : ''}">
        ${ICONS.warn}
        <span>${escapeHtml(alertHere.message)}</span>
        ${alertHere.isHostsPin ? `<button id="alert-unpin-btn" type="button">Unpin</button>` : ''}
      </div>
    `
    : '';

  const defaultIconUrl = defaultBrowser ? getBrowserIconUrl(defaultBrowser) : '';
  const isDefaultRoutedHere = Boolean(
    defaultBrowser && state.activeRoutes.some((r) => r.browser?.id === defaultBrowser.id && r.ip === sel.ip)
  );
  const otherBrowsers = defaultBrowser
    ? browsers.filter((b) => b.id !== defaultBrowser.id)
    : browsers;
  const showLaunchMenu = otherBrowsers.length > 0 || state.activeRoutes.length > 0;

  const launchFooterHtml = defaultBrowser
    ? `
      <div class="inspector-footer">
        <div class="split-launch" id="split-launch-wrap">
          <button
            class="launch-main-btn ${showLaunchMenu ? '' : 'solo'}"
            id="launch-browser-btn"
            type="button"
            ${isDefaultRoutedHere ? 'disabled' : ''}
            title="${
              isDefaultRoutedHere
                ? `${escapeHtml(defaultBrowser.name)} is already routed to ${escapeHtml(sel.ip)}`
                : `Launch ${escapeHtml(defaultBrowser.name)} using your default profile routed to ${escapeHtml(sel.ip)}`
            }"
          >
            ${
              defaultIconUrl
                ? `<img class="browser-icon-16" src="${escapeHtml(defaultIconUrl)}" alt="" />`
                : ICONS.launch
            }
            <span>${isDefaultRoutedHere ? 'Routed here' : `Launch in ${escapeHtml(defaultBrowser.name)}`}</span>
          </button>
          ${
            showLaunchMenu
              ? `
                <button
                  class="launch-drop-btn"
                  id="launch-drop-btn"
                  type="button"
                  title="Other browsers and overrides"
                  aria-haspopup="menu"
                  aria-expanded="${state.launchMenuOpen ? 'true' : 'false'}"
                >
                  ${ICONS.chevronDown}
                </button>
                <div class="fluent-flyout from-bottom-right ${state.launchMenuOpen ? 'open' : ''}" id="launch-flyout" role="menu">
                  ${otherBrowsers
                    .map((b) => {
                      const icon = getBrowserIconUrl(b);
                      const otherRoutedHere = state.activeRoutes.some(
                        (r) => r.browser?.id === b.id && r.ip === sel.ip
                      );
                      return `
                        <button
                          class="flyout-item"
                          data-launch-browser="${escapeHtml(b.id)}"
                          type="button"
                          role="menuitem"
                          ${otherRoutedHere ? 'disabled' : ''}
                        >
                          ${icon ? `<img class="browser-icon-16" src="${escapeHtml(icon)}" alt="" />` : ICONS.launch}
                          <span>${otherRoutedHere ? `${escapeHtml(b.name)} (Routed here)` : `Open in ${escapeHtml(b.name)}`}</span>
                        </button>
                      `;
                    })
                    .join('')}
                  ${otherBrowsers.length > 0 && state.activeRoutes.length > 0 ? '<div class="flyout-sep"></div>' : ''}
                  ${state.activeRoutes
                    .map(
                      (r) => `
                        <button class="flyout-item danger" data-reset-browser="${escapeHtml(r.browser.id)}" type="button" role="menuitem">
                          ${ICONS.reset}
                          <span>Reset ${escapeHtml(r.browser.name)} Override</span>
                        </button>
                      `
                    )
                    .join('')}
                  <div class="flyout-sep"></div>
                  <button class="flyout-item" id="flyout-open-settings" type="button" role="menuitem">
                    ${ICONS.settings}
                    <span>Default Browser Settings…</span>
                  </button>
                </div>
              `
              : ''
          }
        </div>
      </div>
    `
    : '';

  const isFav = isFavoriteIP(sel.ip);

  pane.innerHTML = `
    <div class="inspector-header">
      <div class="inspector-title-group">
        <span class="inspector-ip">${escapeHtml(sel.ip)}</span>
        ${badge}
      </div>
      <div class="inspector-tools" id="more-menu-wrap">
        <button
          class="cmd-btn icon-only fav-tool-btn ${isFav ? 'active' : ''}"
          id="inspector-fav-btn"
          type="button"
          title="${isFav ? 'Remove from Favorites' : 'Add to Favorites'}"
        >
          ${isFav ? ICONS.starFilled : ICONS.star}
        </button>
        <button
          class="cmd-btn icon-only ${isLive ? 'toggled-good' : ''}"
          id="live-toggle-btn"
          type="button"
          title="${isLive ? 'Stop live monitor (Ctrl+L)' : 'Stream warm pings every 1.5s (Ctrl+L)'}"
        >
          ${ICONS.pulse}
        </button>
        <button
          class="cmd-btn icon-only"
          id="retest-btn"
          type="button"
          ${isRetesting || state.scanning ? 'disabled' : ''}
          title="Retest this PoP with 5 warm probes"
        >
          ${isRetesting ? '<span class="spinner"></span>' : ICONS.refresh}
        </button>
        <button
          class="cmd-btn icon-only"
          id="more-menu-btn"
          type="button"
          title="More actions"
          aria-haspopup="menu"
          aria-expanded="${state.moreMenuOpen ? 'true' : 'false'}"
        >
          ${ICONS.more}
        </button>
        <div class="fluent-flyout from-top-right ${state.moreMenuOpen ? 'open' : ''}" id="more-flyout" role="menu">
          <button class="flyout-item" id="copy-flag-btn" type="button" role="menuitem">
            ${ICONS.copy}
            <span>Copy Launch Flag</span>
          </button>
          <div class="flyout-sep"></div>
          <button
            class="flyout-item ${isPinned ? 'danger' : ''}"
            id="pin-btn"
            type="button"
            role="menuitem"
            ${state.pinBusy ? 'disabled' : ''}
          >
            ${isPinned ? ICONS.x : ICONS.pin}
            <span>${
              isPinned
                ? state.env?.platform === 'linux'
                  ? 'Remove /etc/hosts Pin'
                  : 'Remove Hosts Pin'
                : state.env?.platform === 'linux'
                  ? 'Pin to /etc/hosts…'
                  : 'Pin to Hosts File…'
            }</span>
          </button>
          ${
            isCustomIP
              ? `
                <div class="flyout-sep"></div>
                <button class="flyout-item danger" id="remove-custom-btn" type="button" role="menuitem">
                  ${ICONS.trash}
                  <span>Remove Custom IP</span>
                </button>
              `
              : ''
          }
        </div>
      </div>
    </div>

    <div class="inspector-body">
      <div class="hero-block">
        <div class="hero-ms ${tier === 'fast' ? 'fast' : ''}">${sel.error ? 'Error' : fmtMs(displayMs)}</div>
        <div class="hero-sub">${heroSubHtml}</div>
      </div>

      ${alertBannerHtml}

      ${
        !sel.error
          ? `
        <div class="section-card">
          <div class="section-cap">
            <span>Route Breakdown</span>
            <span>${sel.originVerified ? escapeHtml(sel.location ? `${sel.location} · AWS JP` : 'AWS JP verified') : `HTTP ${sel.statusCode}`}</span>
          </div>
          <div class="hop-track-wrap" title="Vertical tick = AWS Tokyo direct floor (${fmtMs(baseMs)})">
            <div class="hop-track">
              <div class="hop-edge" style="width:${edgePct.toFixed(1)}%"></div>
              <div class="hop-origin ${tier === 'fast' ? 'fast' : ''}" style="width:${originPct.toFixed(1)}%"></div>
            </div>
            ${basePct !== null ? `<div class="baseline-marker" style="left:${basePct.toFixed(1)}%"></div>` : ''}
          </div>
          <div class="hop-legend">
            <span class="leg-item"><span class="swatch edge"></span>Edge ${edgeMs.toFixed(1)} ms</span>
            <span class="leg-item"><span class="swatch origin ${tier === 'fast' ? 'fast' : ''}"></span>Origin leg ${originLegMs.toFixed(1)} ms</span>
          </div>
        </div>
      `
          : ''
      }

      <div class="section-card">${chartHtml}</div>

      ${renderDetailsCard(sel)}
    </div>

    ${launchFooterHtml}
  `;

  document.getElementById('inspector-fav-btn')?.addEventListener('click', () => {
    void handleToggleFavorite(sel.ip);
  });

  document.getElementById('live-toggle-btn')?.addEventListener('click', () => {
    void handleToggleLive(sel.ip);
  });

  document.getElementById('retest-btn')?.addEventListener('click', () => {
    void handleRetest(sel);
  });

  document.getElementById('more-menu-btn')?.addEventListener('click', (e) => {
    e.stopPropagation();
    state.moreMenuOpen = !state.moreMenuOpen;
    state.launchMenuOpen = false;
    document.getElementById('more-flyout')?.classList.toggle('open', state.moreMenuOpen);
    document.getElementById('launch-flyout')?.classList.remove('open');
  });

  document.getElementById('copy-flag-btn')?.addEventListener('click', () => {
    state.moreMenuOpen = false;
    document.getElementById('more-flyout')?.classList.remove('open');
    void handleCopyFlag(sel.ip);
  });

  document.getElementById('pin-btn')?.addEventListener('click', () => {
    state.moreMenuOpen = false;
    document.getElementById('more-flyout')?.classList.remove('open');
    if (isPinned) void handleUnpin();
    else void handlePin(sel.ip);
  });

  document.getElementById('alert-unpin-btn')?.addEventListener('click', () => {
    void handleUnpin();
  });

  document.getElementById('remove-custom-btn')?.addEventListener('click', () => {
    state.moreMenuOpen = false;
    document.getElementById('more-flyout')?.classList.remove('open');
    void handleRemoveCustomIP(sel.ip);
  });

  pane.querySelectorAll<HTMLButtonElement>('[data-reset-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.resetBrowser;
      state.launchMenuOpen = false;
      document.getElementById('launch-flyout')?.classList.remove('open');
      if (id) void handleClearBrowserOverride(id);
    });
  });

  document.getElementById('launch-browser-btn')?.addEventListener('click', () => {
    if (defaultBrowser) {
      void handleLaunchBrowser(defaultBrowser.id, sel.ip);
    }
  });

  document.getElementById('launch-drop-btn')?.addEventListener('click', (e) => {
    e.stopPropagation();
    state.launchMenuOpen = !state.launchMenuOpen;
    state.moreMenuOpen = false;
    document.getElementById('launch-flyout')?.classList.toggle('open', state.launchMenuOpen);
    document.getElementById('more-flyout')?.classList.remove('open');
  });

  pane.querySelectorAll<HTMLButtonElement>('[data-launch-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const browserId = btn.dataset.launchBrowser;
      state.launchMenuOpen = false;
      document.getElementById('launch-flyout')?.classList.remove('open');
      if (browserId) {
        void handleLaunchBrowser(browserId, sel.ip);
      }
    });
  });

  document.getElementById('flyout-open-settings')?.addEventListener('click', () => {
    state.launchMenuOpen = false;
    openSettingsDialog();
  });
}

function renderCustomDialog() {
  const backdrop = document.getElementById('custom-dialog-backdrop');
  if (!backdrop) return;
  backdrop.classList.toggle('open', state.customDialogOpen);

  const errEl = document.getElementById('custom-ip-error');
  if (errEl) {
    errEl.textContent = state.customError;
    errEl.style.display = state.customError ? 'block' : 'none';
  }

  const submitBtn = document.getElementById('custom-ip-submit') as HTMLButtonElement | null;
  if (submitBtn) {
    submitBtn.disabled = state.customBusy;
    submitBtn.innerHTML = state.customBusy ? '<span class="spinner"></span><span>Probing…</span>' : 'Probe IP';
  }
}

function renderSettingsDialog() {
  const backdrop = document.getElementById('settings-dialog-backdrop');
  const body = document.getElementById('settings-dialog-body');
  if (!backdrop || !body) return;

  backdrop.classList.toggle('open', state.settingsOpen);
  if (!state.settingsOpen) return;

  const browsers = state.env?.browsers ?? [];
  const defaultBrowser = getDefaultBrowser();

  const browserChoicesHtml =
    browsers.length > 0
      ? browsers
          .map((b) => {
            const icon = getBrowserIconUrl(b);
            const selected = defaultBrowser?.id === b.id;
            return `
              <button
                class="browser-choice ${selected ? 'selected' : ''}"
                data-default-browser="${escapeHtml(b.id)}"
                type="button"
              >
                ${icon ? `<img class="browser-icon-16" src="${escapeHtml(icon)}" alt="" />` : ICONS.launch}
                <span>${escapeHtml(b.name)}</span>
                <span class="radio-dot" aria-hidden="true"></span>
              </button>
            `;
          })
          .join('')
      : `<div class="settings-empty">No supported Chromium browsers detected (Vivaldi, Chrome, SRWare Iron, Edge, Brave, Chromium).</div>`;

  const routesHtml =
    state.activeRoutes.length > 0
      ? `
        <div class="settings-routes-list">
          ${state.activeRoutes
            .map((r) => {
              const icon = getBrowserIconUrl(r.browser);
              return `
                <div class="settings-route-row">
                  ${icon ? `<img class="browser-icon-16" src="${escapeHtml(icon)}" alt="" />` : ''}
                  <span>${escapeHtml(r.browser.name)}</span>
                  <code>${escapeHtml(r.ip)}</code>
                  <button
                    class="inline-reset-btn"
                    style="margin-left:8px;"
                    data-reset-browser="${escapeHtml(r.browser.id)}"
                    type="button"
                    title="Relaunch ${escapeHtml(r.browser.name)} with normal DNS"
                  >Reset</button>
                </div>
              `;
            })
            .join('')}
        </div>
      `
      : `<div class="settings-empty">No browsers are currently running with a SkyCurrent PoP override.</div>`;

  const favoritesHtml = `
    <div class="dialog-section">
      <div class="dialog-section-header">
        <div class="dialog-section-label" style="margin-bottom:0;">Favorites</div>
        ${
          state.favoriteIPs.length > 0
            ? `<button class="inline-danger-btn" id="clear-favorites-btn" type="button">Clear All Favorites</button>`
            : ''
        }
      </div>
      ${
        state.favoriteIPs.length > 0
          ? `
            <div class="settings-routes-list">
              ${state.favoriteIPs
                .map(
                  (ip) => `
                    <div class="settings-route-row">
                      <span class="inline-fav-star">${ICONS.starFilled}</span>
                      <code style="margin-left:0;color:var(--text-primary);">${escapeHtml(ip)}</code>
                      <button class="icon-remove-btn" data-remove-favorite-ip="${escapeHtml(ip)}" type="button" title="Remove ${escapeHtml(ip)} from favorites">
                        ${ICONS.trash}
                      </button>
                    </div>
                  `
                )
                .join('')}
            </div>
          `
          : `<div class="settings-empty">No favorite edge nodes. Click the star next to any PoP to keep it in the list.</div>`
      }
    </div>
  `;

  const customIpsHtml =
    state.customIPs.length > 0
      ? `
        <div class="dialog-section">
          <div class="dialog-section-label">Saved Custom IPs</div>
          <div class="settings-routes-list">
            ${state.customIPs
              .map(
                (ip) => `
                  <div class="settings-route-row">
                    <code style="margin-left:0;color:var(--text-primary);">${escapeHtml(ip)}</code>
                    <button class="icon-remove-btn" data-remove-custom-ip="${escapeHtml(ip)}" type="button" title="Remove ${escapeHtml(ip)}">
                      ${ICONS.trash}
                    </button>
                  </div>
                `
              )
              .join('')}
          </div>
        </div>
      `
      : '';

  const isLinux = state.env?.platform === 'linux';
  const startupTitle = isLinux ? 'Launch at login' : 'Launch at Windows startup';
  const startupSub = isLinux
    ? 'Creates an XDG autostart entry (~/.config/autostart/skycurrent.desktop) for GNOME & KDE Plasma.'
    : 'Starts quietly in the System Tray when you sign in.';

  body.innerHTML = `
    <h2 class="dialog-title" id="settings-dialog-title">Settings</h2>

    <div class="dialog-section">
      <div class="dialog-section-label">General</div>
      <div class="fluent-select-row">
        <span class="fluent-toggle-label">
          <span>Auto-refresh PoPs</span>
          <span class="fluent-toggle-sub">Automatically rescan Akamai edge nodes on an interval. Right-click Scan to change quickly.</span>
        </span>
        <select class="fluent-select" id="select-auto-refresh">
          ${AUTO_REFRESH_OPTIONS.map(
            (opt) =>
              `<option value="${opt.seconds}" ${state.autoRefreshSeconds === opt.seconds ? 'selected' : ''}>${escapeHtml(opt.label)}</option>`
          ).join('')}
        </select>
      </div>
      <label class="fluent-toggle-row">
        <span class="fluent-toggle-label">
          <span>Show favorites first</span>
          <span class="fluent-toggle-sub">Keep favorited edge nodes pinned at the top of the table.</span>
        </span>
        <span class="fluent-switch">
          <input type="checkbox" id="toggle-favorites-first" ${state.sortFavoritesFirst ? 'checked' : ''} />
          <span class="fluent-switch-track"></span>
        </span>
      </label>
      <label class="fluent-toggle-row">
        <span class="fluent-toggle-label">
          <span>${startupTitle}</span>
          <span class="fluent-toggle-sub">${startupSub}</span>
        </span>
        <span class="fluent-switch">
          <input type="checkbox" id="toggle-launch-login" ${state.launchAtLogin ? 'checked' : ''} />
          <span class="fluent-switch-track"></span>
        </span>
      </label>
    </div>

    <div class="dialog-section">
      <div class="dialog-section-label">Default Browser</div>
      <div class="settings-browser-list">${browserChoicesHtml}</div>
      <p class="dialog-desc">Shown on the primary Launch button. Use the dropdown arrow next to Launch to open a PoP in another browser without changing your default.</p>
      <label class="fluent-toggle-row">
        <span class="fluent-toggle-label">
          <span>Hide Chromium flag warning banner</span>
          <span class="fluent-toggle-sub">Adds <code>--test-type</code> to hide the "unsupported command-line flag" bar. Best for a dedicated Granblue browser.</span>
        </span>
        <span class="fluent-switch">
          <input type="checkbox" id="toggle-hide-banner" ${state.hideFlagBanner ? 'checked' : ''} />
          <span class="fluent-switch-track"></span>
        </span>
      </label>
    </div>

    ${favoritesHtml}

    ${customIpsHtml}

    <div class="dialog-section">
      <div class="dialog-section-label">Active Browser Routes</div>
      ${routesHtml}
    </div>

    <div class="settings-version">SkyCurrent ${escapeHtml(state.env?.appVersion || '1.0.0')} (${escapeHtml(state.env?.appBuild || 'dev')})</div>
  `;

  body.querySelectorAll<HTMLButtonElement>('[data-default-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.defaultBrowser;
      if (id && id !== state.defaultBrowserId) {
        state.defaultBrowserId = id;
        void SetDefaultBrowser(id);
        renderSettingsDialog();
        renderInspector();
      }
    });
  });

  document.getElementById('select-auto-refresh')?.addEventListener('change', (e) => {
    const seconds = Number((e.target as HTMLSelectElement).value) || 0;
    void handleSetAutoRefresh(seconds);
  });

  document.getElementById('toggle-favorites-first')?.addEventListener('change', (e) => {
    state.sortFavoritesFirst = (e.target as HTMLInputElement).checked;
    saveSortFavoritesFirst(state.sortFavoritesFirst);
    renderTable();
  });

  document.getElementById('clear-favorites-btn')?.addEventListener('click', () => {
    void handleClearFavorites();
  });

  body.querySelectorAll<HTMLButtonElement>('[data-remove-favorite-ip]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const ip = btn.dataset.removeFavoriteIp;
      if (ip) void handleToggleFavorite(ip);
    });
  });

  document.getElementById('toggle-launch-login')?.addEventListener('change', (e) => {
    const checked = (e.target as HTMLInputElement).checked;
    state.launchAtLogin = checked;
    SetLaunchAtLogin(checked).catch((err) => {
      state.launchAtLogin = !checked;
      renderSettingsDialog();
      setStatus(`Could not update startup setting: ${String(err)}`, 'bad', 4500);
    });
  });

  document.getElementById('toggle-hide-banner')?.addEventListener('change', (e) => {
    const checked = (e.target as HTMLInputElement).checked;
    state.hideFlagBanner = checked;
    void SetHideFlagBanner(checked);
  });

  body.querySelectorAll<HTMLButtonElement>('[data-remove-custom-ip]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const ip = btn.dataset.removeCustomIp;
      if (ip) void handleRemoveCustomIP(ip);
    });
  });

  body.querySelectorAll<HTMLButtonElement>('[data-reset-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.resetBrowser;
      if (id) void handleClearBrowserOverride(id);
    });
  });
}

async function handleToggleFavorite(ip: string) {
  const wasFav = isFavoriteIP(ip);
  try {
    state.favoriteIPs = (await ToggleFavoriteIP(ip)) ?? [];
    setStatus(
      wasFav ? `Removed ${ip} from favorites` : `Added ${ip} to favorites`,
      wasFav ? 'neutral' : 'good',
      3000
    );
    renderTable();
    renderInspector();
    renderSettingsDialog();
  } catch (err) {
    setStatus(`Failed to update favorites: ${String(err)}`, 'bad', 4000);
  }
}

async function handleClearFavorites() {
  try {
    state.favoriteIPs = (await ClearFavoriteIPs()) ?? [];
    setStatus('Cleared all favorites', 'neutral', 3500);
    renderTable();
    renderInspector();
    renderSettingsDialog();
  } catch (err) {
    setStatus(`Failed to clear favorites: ${String(err)}`, 'bad', 4000);
  }
}

async function handleSetAutoRefresh(seconds: number) {
  state.autoRefreshSeconds = seconds;
  try {
    await SetAutoRefreshInterval(seconds);
    const opt = AUTO_REFRESH_OPTIONS.find((o) => o.seconds === seconds);
    setStatus(
      seconds === 0
        ? 'Auto-refresh turned off'
        : `Auto-refresh set to ${(opt?.label ?? '').toLowerCase()}`,
      seconds === 0 ? 'neutral' : 'good',
      3500
    );
    renderCommandBar();
    renderSettingsDialog();
  } catch (err) {
    setStatus(`Failed to update auto-refresh: ${String(err)}`, 'bad', 4000);
  }
}

async function handleToggleLive(ip: string) {
  if (state.liveActive && state.liveIP === ip) {
    state.liveActive = false;
    state.liveIP = null;
    await StopLiveMonitor();
    renderInspector();
    return;
  }

  state.liveActive = true;
  state.liveIP = ip;
  state.liveSamples = [];
  renderInspector();
  try {
    await StartLiveMonitor(ip);
  } catch (err) {
    state.liveActive = false;
    state.liveIP = null;
    setStatus(`Live monitor failed: ${String(err)}`, 'bad', 4000);
    renderInspector();
  }
}

async function triggerScan() {
  if (state.scanning) return;
  if (state.liveActive) {
    state.liveActive = false;
    state.liveIP = null;
    state.liveSamples = [];
  }
  state.scanning = true;
  state.results = [];
  state.userPickedIP = false;
  state.selectedIP = null;
  state.progress = { phase: 'discover', completed: 0, total: 0, message: 'Discovering Akamai PoPs…' };
  setStatus('Measuring AWS Tokyo baseline and discovering Akamai PoPs…');
  renderAll();

  try {
    const summary = await RunScan();
    state.baseline = summary.baseline;
    state.results = summary.results ?? [];
    if (state.env) state.env.pinnedIp = summary.pinnedIp;
    state.scannedAt = summary.scannedAt;
    const best = getBestResult();
    if (!state.userPickedIP || !state.selectedIP || !state.results.some((r) => r.ip === state.selectedIP)) {
      state.selectedIP = best?.ip ?? state.results[0]?.ip ?? null;
    }
    state.statusText = '';
    state.statusTone = 'neutral';
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    if (!msg.toLowerCase().includes('canceled')) {
      setStatus(`Scan failed: ${msg}`, 'bad');
    }
  } finally {
    state.scanning = false;
    renderAll();
  }
}

async function handleRetest(sel: main.ProbeResult) {
  if (state.retestingIP) return;
  state.retestingIP = sel.ip;
  setStatus(`Running 5 warm probes on ${sel.ip}…`);
  renderTable();
  renderInspector();

  try {
    const updated = await RetestIP(sel.ip, sel.sources ?? [], sel.isCurrent);
    state.results = state.results.map((r) => (r.ip === updated.ip ? updated : r));
    setStatus(
      updated.error
        ? `Retest failed for ${updated.ip}: ${updated.error}`
        : `Retested ${updated.ip}: ${fmtMs(updated.originTtfbMs)} median`,
      updated.error ? 'bad' : 'good',
      4500
    );
  } catch (err) {
    setStatus(`Retest failed: ${String(err)}`, 'bad', 4500);
  } finally {
    state.retestingIP = null;
    renderStatusStrip();
    renderTable();
    renderInspector();
  }
}

async function handleAddCustomIP() {
  const input = document.getElementById('custom-ip-input') as HTMLInputElement | null;
  if (!input) return;
  const ip = input.value.trim();
  if (!ip) return;

  state.customBusy = true;
  state.customError = '';
  renderCustomDialog();

  try {
    const res = await AddAndTestIP(ip);
    const exists = state.results.some((r) => r.ip === res.ip);
    state.results = exists
      ? state.results.map((r) => (r.ip === res.ip ? res : r))
      : [...state.results, res];
    if (!state.customIPs.includes(res.ip)) {
      state.customIPs = [...state.customIPs, res.ip];
    }
    state.selectedIP = res.ip;
    state.userPickedIP = true;
    state.inspectorOpen = true;
    input.value = '';
    state.customDialogOpen = false;
    setStatus(
      res.error ? `${res.ip}: ${res.error}` : `Added ${res.ip} (${fmtMs(res.originTtfbMs)})`,
      res.error ? 'bad' : 'good',
      4500
    );
    renderAll();
  } catch (err) {
    state.customError = String(err);
  } finally {
    state.customBusy = false;
    renderCustomDialog();
  }
}

async function handleRemoveCustomIP(ip: string) {
  try {
    const updated = await RemoveCustomIP(ip);
    state.customIPs = updated ?? [];
    const existing = state.results.find((r) => r.ip === ip);
    if (existing) {
      const remaining = (existing.sources ?? []).filter((s) => s !== 'Custom');
      if (remaining.length === 0 && state.env?.pinnedIp !== ip && activeBrowsersForIP(ip).length === 0) {
        state.results = state.results.filter((r) => r.ip !== ip);
        if (state.selectedIP === ip) {
          state.selectedIP = getBestResult()?.ip ?? state.results[0]?.ip ?? null;
        }
      }
    }
    setStatus(`Removed custom IP ${ip}`, 'neutral', 3500);
    renderAll();
  } catch (err) {
    setStatus(`Could not remove ${ip}: ${String(err)}`, 'bad', 4000);
  }
}

async function handleCopyFlag(ip: string) {
  try {
    const flag = await GetLaunchFlag(ip);
    const ok = await ClipboardSetText(flag);
    if (!ok && navigator.clipboard) {
      await navigator.clipboard.writeText(flag);
    }
    setStatus(`Copied launch flag for ${ip}`, 'good', 3500);
  } catch (err) {
    setStatus(`Failed to copy flag: ${String(err)}`, 'bad', 4000);
  }
}

async function handleLaunchBrowser(browserId: string, ip: string) {
  const browser =
    state.env?.browsers.find((b) => b.id === browserId) ?? getDefaultBrowser();
  if (!browser) return;

  try {
    const result = await LaunchBrowser(browser.id, ip);
    if (result === 'canceled') {
      return;
    }
    const verb = result === 'restarted' ? 'Restarted' : 'Launched';
    setStatus(`${verb} ${browser.name} routed to ${ip}`, 'good', 4500);
  } catch (err) {
    setStatus(`Could not launch ${browser.name}: ${String(err)}`, 'bad', 4500);
  }
}

async function handleClearBrowserOverride(browserId: string) {
  const route = state.activeRoutes.find((r) => r.browser?.id === browserId);
  const name = route?.browser?.name ?? 'browser';
  try {
    const result = await ClearBrowserOverride(browserId);
    if (result === 'canceled') return;
    setStatus(
      result === 'restarted'
        ? `Relaunched ${name} with normal DNS`
        : `Cleared ${name} override`,
      'good',
      4500
    );
  } catch (err) {
    setStatus(`Could not reset ${name}: ${String(err)}`, 'bad', 4500);
  }
}

async function handlePin(ip: string) {
  state.pinBusy = true;
  renderInspector();
  setStatus(`Requesting administrator permission to pin ${ip}…`);

  try {
    const pinned = await PinIP(ip);
    if (state.env) state.env.pinnedIp = pinned;
    state.results = state.results.map((r) => ({ ...r, isPinned: r.ip === pinned }) as main.ProbeResult);
    setStatus(`Pinned ${pinned} to hosts and flushed DNS`, 'good', 5500);
  } catch (err) {
    setStatus(`Pin canceled or failed: ${String(err)}`, 'bad', 4500);
  } finally {
    state.pinBusy = false;
    renderAll();
  }
}

async function handleUnpin() {
  state.pinBusy = true;
  renderInspector();
  setStatus('Removing SkyCurrent hosts pin…');

  try {
    const pinned = await UnpinIP();
    if (state.env) state.env.pinnedIp = pinned;
    state.results = state.results.map((r) => ({ ...r, isPinned: false }) as main.ProbeResult);
    setStatus('Removed hosts pin and flushed DNS', 'good', 4500);
  } catch (err) {
    setStatus(`Unpin failed: ${String(err)}`, 'bad', 4500);
  } finally {
    state.pinBusy = false;
    renderAll();
  }
}

async function bootstrap() {
  mountShell();

  EventsOn('scan:baseline', (baseline: main.BaselineResult) => {
    state.baseline = baseline;
    renderCommandBar();
    renderStatusStrip();
  });

  EventsOn('scan:result', (res: main.ProbeResult) => {
    const exists = state.results.some((r) => r.ip === res.ip);
    state.results = exists
      ? state.results.map((r) => (r.ip === res.ip ? res : r))
      : [...state.results, res];
    if (!state.userPickedIP) {
      const best = getBestResult();
      state.selectedIP = best?.ip ?? state.results[0]?.ip ?? null;
    }
    renderStatusStrip();
    renderTable();
    renderInspector();
  });

  EventsOn('scan:progress', (p: ScanProgress) => {
    state.progress = p;
    if (p.message && state.scanning) {
      setStatus(p.message);
    }
    renderProgress();
  });

  EventsOn('live:sample', (sample: LiveSample) => {
    if (!state.liveActive || sample.ip !== state.liveIP) return;
    state.liveSamples = [...state.liveSamples.slice(-23), sample];
    renderInspector();
  });

  EventsOn('browser:routes', (routes: main.ActiveBrowserRoute[]) => {
    state.activeRoutes = routes ?? [];
    renderTable();
    renderStatusStrip();
    renderInspector();
    renderSettingsDialog();
  });

  EventsOn('hosts:pinned', (pinnedIp: string) => {
    if (state.env) state.env.pinnedIp = pinnedIp || '';
    state.results = state.results.map(
      (r) => ({ ...r, isPinned: Boolean(pinnedIp) && r.ip === pinnedIp }) as main.ProbeResult
    );
    renderTable();
    renderStatusStrip();
    renderInspector();
  });

  EventsOn('scan:locations', (locMap: Record<string, string>) => {
    if (!locMap) return;
    let changed = false;
    state.results = state.results.map((r) => {
      const loc = locMap[r.ip];
      if (loc && r.location !== loc) {
        changed = true;
        return { ...r, location: loc } as main.ProbeResult;
      }
      return r;
    });
    if (changed) {
      renderTable();
      renderInspector();
    }
  });

  EventsOn('route:alert', (alert: main.RouteHealthAlert | null) => {
    state.routeAlert = alert ?? null;
    renderStatusStrip();
    renderInspector();
  });

  EventsOn('menu:scan', () => {
    void triggerScan();
  });

  EventsOn('menu:unpin', () => {
    if (state.env?.pinnedIp) void handleUnpin();
  });

  try {
    const env = await GetEnvironment();
    state.env = env;
    document.documentElement.dataset.platform = env.platform || 'windows';
    document.documentElement.dataset.desktop = env.desktopEnv || env.platform || 'windows';
    document.documentElement.dataset.mica = env.supportsMica ? 'true' : 'false';
    if (env.accentColor) {
      applyWindowsAccentColor(env.accentColor);
      window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
        if (state.env?.accentColor) applyWindowsAccentColor(state.env.accentColor);
      });
    }
    state.defaultBrowserId = env.defaultBrowserId || env.browsers?.[0]?.id || '';
    state.customIPs = env.customIps ?? [];
    state.favoriteIPs = env.favoriteIps ?? [];
    state.autoRefreshSeconds = env.autoRefreshSeconds ?? 0;
    state.hideFlagBanner = Boolean(env.hideFlagBanner);
    state.launchAtLogin = Boolean(env.launchAtLogin);
    state.activeRoutes = env.activeRoutes ?? [];
    state.routeAlert = env.routeAlert ?? null;
    renderAll();
    void triggerScan();
  } catch (err) {
    setStatus(`Initialization error: ${String(err)}`, 'bad');
  }
}

void bootstrap();
