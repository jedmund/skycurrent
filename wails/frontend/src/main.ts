import './style.css';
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
import { renderCustomDialog, renderSettingsDialog, type SettingsActions } from './ui/dialogs';
import { renderInspector, type InspectorActions } from './ui/inspector';
import { fmtMs } from './lib/ranking';
import { mountShell } from './ui/shell';
import {
  activeBrowsersForIP,
  getBestResult,
  getDefaultBrowser,
  isFavoriteIP,
  state,
} from './lib/state';
import {
  renderCommandBar,
  renderFilterButtons,
  renderProgress,
  renderStatusStrip,
} from './ui/statusBar';
import {
  openAutoRefreshContextMenu,
  renderTable,
  renderTableHead,
  syncSelectedRow,
  type TableActions,
} from './ui/table';
import { applyWindowsAccentColor } from './ui/theme';
import { AUTO_REFRESH_OPTIONS, type LiveSample, type ScanProgress } from './lib/types';

let statusTimer: number | undefined;

const tableActions: TableActions = {
  onSelectRow: (ip, openInsp) => {
    void selectRow(ip, openInsp);
  },
  onToggleFavorite: (ip) => {
    void handleToggleFavorite(ip);
  },
  onTriggerScan: () => {
    void triggerScan();
  },
  onSetAutoRefresh: (seconds) => {
    void handleSetAutoRefresh(seconds);
  },
  onLaunchBrowser: (browserId, ip) => {
    void handleLaunchBrowser(browserId, ip);
  },
  onRetest: (row) => {
    void handleRetest(row);
  },
  onCopyFlag: (ip) => {
    void handleCopyFlag(ip);
  },
  onPin: (ip) => {
    void handlePin(ip);
  },
  onUnpin: () => {
    void handleUnpin();
  },
  onSettingsSync: () => {
    renderSettingsDialog(settingsActions);
  },
};

const inspectorActions: InspectorActions = {
  onToggleFavorite: (ip) => {
    void handleToggleFavorite(ip);
  },
  onToggleLive: (ip) => {
    void handleToggleLive(ip);
  },
  onRetest: (sel) => {
    void handleRetest(sel);
  },
  onCopyFlag: (ip) => {
    void handleCopyFlag(ip);
  },
  onPin: (ip) => {
    void handlePin(ip);
  },
  onUnpin: () => {
    void handleUnpin();
  },
  onRemoveCustomIP: (ip) => {
    void handleRemoveCustomIP(ip);
  },
  onLaunchBrowser: (browserId, ip) => {
    void handleLaunchBrowser(browserId, ip);
  },
  onClearBrowserOverride: (browserId) => {
    void handleClearBrowserOverride(browserId);
  },
  onOpenSettings: () => {
    openSettingsDialog();
  },
};

const settingsActions: SettingsActions = {
  onSetDefaultBrowser: (id) => {
    state.defaultBrowserId = id;
    void SetDefaultBrowser(id);
    renderSettingsDialog(settingsActions);
    renderInspector(inspectorActions);
  },
  onSetLaunchAtLogin: (checked) => {
    state.launchAtLogin = checked;
    SetLaunchAtLogin(checked).catch((err) => {
      state.launchAtLogin = !checked;
      renderSettingsDialog(settingsActions);
      setStatus(`Could not update startup setting: ${String(err)}`, 'bad', 4500);
    });
  },
  onSetHideFlagBanner: (checked) => {
    state.hideFlagBanner = checked;
    void SetHideFlagBanner(checked);
  },
  onSetAutoRefresh: (seconds) => {
    void handleSetAutoRefresh(seconds);
  },
  onToggleFavorite: (ip) => {
    void handleToggleFavorite(ip);
  },
  onClearFavorites: () => {
    void handleClearFavorites();
  },
  onRemoveCustomIP: (ip) => {
    void handleRemoveCustomIP(ip);
  },
  onClearBrowserOverride: (id) => {
    void handleClearBrowserOverride(id);
  },
  onSortOrderChanged: () => {
    renderTable(tableActions);
  },
};

function setStatus(text: string, tone: 'neutral' | 'good' | 'bad' = 'neutral', autoResetMs = 0) {
  state.statusText = text;
  state.statusTone = tone;
  if (statusTimer) {
    window.clearTimeout(statusTimer);
    statusTimer = undefined;
  }
  renderStatusStrip(tableActions);
  if (autoResetMs > 0) {
    statusTimer = window.setTimeout(() => {
      state.statusText = '';
      state.statusTone = 'neutral';
      renderStatusStrip(tableActions);
    }, autoResetMs);
  }
}

function renderAll() {
  renderCommandBar();
  renderFilterButtons();
  renderProgress();
  renderTableHead(tableActions);
  renderTable(tableActions);
  renderStatusStrip(tableActions);
  renderInspector(inspectorActions);
  renderSettingsDialog(settingsActions);
  renderCustomDialog();
}

function toggleInspector() {
  state.inspectorOpen = !state.inspectorOpen;
  state.moreMenuOpen = false;
  state.launchMenuOpen = false;
  renderCommandBar();
  renderInspector(inspectorActions);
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
  renderSettingsDialog(settingsActions);
}

function closeSettingsDialog() {
  state.settingsOpen = false;
  renderSettingsDialog(settingsActions);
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
  syncSelectedRow();
  renderInspector(inspectorActions);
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
    renderTable(tableActions);
    renderInspector(inspectorActions);
    renderSettingsDialog(settingsActions);
  } catch (err) {
    setStatus(`Failed to update favorites: ${String(err)}`, 'bad', 4000);
  }
}

async function handleClearFavorites() {
  try {
    state.favoriteIPs = (await ClearFavoriteIPs()) ?? [];
    setStatus('Cleared all favorites', 'neutral', 3500);
    renderTable(tableActions);
    renderInspector(inspectorActions);
    renderSettingsDialog(settingsActions);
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
    renderSettingsDialog(settingsActions);
  } catch (err) {
    setStatus(`Failed to update auto-refresh: ${String(err)}`, 'bad', 4000);
  }
}

async function handleToggleLive(ip: string) {
  if (state.liveActive && state.liveIP === ip) {
    state.liveActive = false;
    state.liveIP = null;
    await StopLiveMonitor();
    renderInspector(inspectorActions);
    return;
  }

  state.liveActive = true;
  state.liveIP = ip;
  state.liveSamples = [];
  renderInspector(inspectorActions);
  try {
    await StartLiveMonitor(ip);
  } catch (err) {
    state.liveActive = false;
    state.liveIP = null;
    setStatus(`Live monitor failed: ${String(err)}`, 'bad', 4000);
    renderInspector(inspectorActions);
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
  renderTable(tableActions);
  renderInspector(inspectorActions);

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
    renderStatusStrip(tableActions);
    renderTable(tableActions);
    renderInspector(inspectorActions);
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
      if (
        remaining.length === 0 &&
        state.env?.pinnedIp !== ip &&
        !isFavoriteIP(ip) &&
        activeBrowsersForIP(ip).length === 0
      ) {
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
  const browser = state.env?.browsers.find((b) => b.id === browserId) ?? getDefaultBrowser();
  if (!browser) return;

  try {
    const result = await LaunchBrowser(browser.id, ip);
    if (result === 'canceled') return;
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
      result === 'restarted' ? `Relaunched ${name} with normal DNS` : `Cleared ${name} override`,
      'good',
      4500
    );
  } catch (err) {
    setStatus(`Could not reset ${name}: ${String(err)}`, 'bad', 4500);
  }
}

async function handlePin(ip: string) {
  state.pinBusy = true;
  renderInspector(inspectorActions);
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
  renderInspector(inspectorActions);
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
  mountShell({
    onTriggerScan: () => {
      void triggerScan();
    },
    onScanContextMenu: (x, y) => openAutoRefreshContextMenu(x, y, tableActions),
    onOpenCustomDialog: () => openCustomDialog(),
    onCloseCustomDialog: () => closeCustomDialog(),
    onSubmitCustomIP: () => {
      void handleAddCustomIP();
    },
    onOpenSettings: () => openSettingsDialog(),
    onCloseSettings: () => closeSettingsDialog(),
    onToggleInspector: () => toggleInspector(),
    onFilterModeChange: (mode) => {
      if (state.filterMode !== mode) {
        state.filterMode = mode;
        renderFilterButtons();
        renderTable(tableActions);
      }
    },
    onToggleLive: (ip) => {
      if (!state.inspectorOpen) {
        state.inspectorOpen = true;
        renderCommandBar();
      }
      void handleToggleLive(ip);
    },
    onSelectRow: (ip, openInsp) => {
      void selectRow(ip, openInsp);
    },
    onQuit: () => {
      void QuitApp();
    },
  });

  EventsOn('scan:baseline', (baseline: main.BaselineResult) => {
    state.baseline = baseline;
    renderCommandBar();
    renderStatusStrip(tableActions);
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
    renderStatusStrip(tableActions);
    renderTable(tableActions);
    renderInspector(inspectorActions);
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
    renderInspector(inspectorActions);
  });

  EventsOn('browser:routes', (routes: main.ActiveBrowserRoute[]) => {
    state.activeRoutes = routes ?? [];
    renderTable(tableActions);
    renderStatusStrip(tableActions);
    renderInspector(inspectorActions);
    renderSettingsDialog(settingsActions);
  });

  EventsOn('hosts:pinned', (pinnedIp: string) => {
    if (state.env) state.env.pinnedIp = pinnedIp || '';
    state.results = state.results.map(
      (r) => ({ ...r, isPinned: Boolean(pinnedIp) && r.ip === pinnedIp }) as main.ProbeResult
    );
    renderTable(tableActions);
    renderStatusStrip(tableActions);
    renderInspector(inspectorActions);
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
      renderTable(tableActions);
      renderInspector(inspectorActions);
    }
  });

  EventsOn('route:alert', (alert: main.RouteHealthAlert | null) => {
    state.routeAlert = alert ?? null;
    renderStatusStrip(tableActions);
    renderInspector(inspectorActions);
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
