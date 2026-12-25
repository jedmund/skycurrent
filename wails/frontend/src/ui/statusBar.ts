import { ICONS, getBrowserIconUrl } from './icons';
import { escapeHtml, fmtMs } from '../lib/ranking';
import {
  cycleBottomPillMode,
  getAvailableBottomPillModes,
  getBestResult,
  getCurrentResult,
  getResolvedBottomPillMode,
  state,
} from '../lib/state';
import { AUTO_REFRESH_OPTIONS } from '../lib/types';

export interface StatusStripActions {
  onSelectRow: (ip: string, openInspector?: boolean) => void;
  onUnpin: () => void;
}

export function renderCommandBar() {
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
      ? `Scan Akamai nodes (Ctrl+R) · Auto-refresh every ${autoOpt.short} · Right-click to change`
      : 'Scan Akamai nodes (Ctrl+R) · Right-click for auto-refresh';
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

export function renderFilterButtons() {
  document.getElementById('seg-all')?.classList.toggle('active', state.filterMode === 'all');
  document.getElementById('seg-clusters')?.classList.toggle('active', state.filterMode === 'clusters');
}

export function renderProgress() {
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

export function renderStatusStrip(actions: StatusStripActions) {
  const pill = document.getElementById('status-pill');
  const verdictEl = document.getElementById('verdict-line');
  if (!pill || !verdictEl) return;

  const modes = getAvailableBottomPillModes();
  const mode = getResolvedBottomPillMode();
  const canCycle = modes.length > 1;

  pill.classList.remove('warning', 'critical', 'clickable');
  pill.classList.toggle('clickable', canCycle);

  if (state.statusTone === 'bad' && state.statusText) {
    verdictEl.innerHTML = `<span class="bad">${escapeHtml(state.statusText)}</span>`;
    pill.title = '';
  } else if (state.statusTone === 'good' && state.statusText) {
    verdictEl.innerHTML = `<span class="good">${escapeHtml(state.statusText)}</span>`;
    pill.title = '';
  } else if (state.scanning && !getBestResult()) {
    verdictEl.textContent =
      state.progress.message || 'Measuring AWS Tokyo baseline and discovering Akamai nodes…';
    pill.title = '';
  } else if (mode.startsWith('browser:')) {
    const browserId = mode.slice('browser:'.length);
    const route = state.activeRoutes.find((r) => r.browser?.id === browserId);
    if (route) {
      const iconUrl = getBrowserIconUrl(route.browser);
      const iconHtml = iconUrl
        ? `<img class="row-browser-icon" src="${escapeHtml(iconUrl)}" alt="" />`
        : '';
      const res = state.results.find((r) => r.ip === route.ip);
      const best = getBestResult();

      if (res?.error) {
        pill.classList.add('critical');
        verdictEl.innerHTML = `${iconHtml}<code>${escapeHtml(route.ip)}</code> is unreachable`;
      } else if (res && best && best.ip !== route.ip && res.originTtfbMs - best.originTtfbMs >= 8) {
        const diff = res.originTtfbMs - best.originTtfbMs;
        if (diff >= 45) pill.classList.add('warning');
        verdictEl.innerHTML = `${iconHtml}<code>${escapeHtml(route.ip)}</code> is <strong>${diff.toFixed(0)} ms slower</strong> than best`;
      } else if (res && res.originTtfbMs > 0) {
        verdictEl.innerHTML = `${iconHtml}<code>${escapeHtml(route.ip)}</code> (${res.originTtfbMs.toFixed(0)} ms) <span class="good">is optimal</span>`;
      } else {
        verdictEl.innerHTML = `${iconHtml}<code>${escapeHtml(route.ip)}</code>`;
      }
      pill.title = `${route.browser.name} is routed to ${route.ip}${canCycle ? ' · Click to switch view' : ''}`;
    }
  } else if (mode === 'hosts' && state.env?.pinnedIp) {
    const pinned = state.env.pinnedIp;
    const res = state.results.find((r) => r.ip === pinned);
    const best = getBestResult();
    if (res?.error) {
      pill.classList.add('critical');
      verdictEl.innerHTML = `<span>Pinned</span> <code>${escapeHtml(pinned)}</code> is unreachable <button class="pill-unpin-btn" id="status-unpin-btn" type="button">Unpin</button>`;
    } else if (res && best && best.ip !== pinned && res.originTtfbMs - best.originTtfbMs >= 8) {
      pill.classList.add('warning');
      const diff = res.originTtfbMs - best.originTtfbMs;
      verdictEl.innerHTML = `<span>Pinned</span> <code>${escapeHtml(pinned)}</code> · ${diff.toFixed(0)} ms slower than best <button class="pill-unpin-btn" id="status-unpin-btn" type="button">Unpin</button>`;
    } else if (res && res.originTtfbMs > 0) {
      pill.classList.add('warning');
      verdictEl.innerHTML = `<span>Pinned</span> <code>${escapeHtml(pinned)}</code> (${res.originTtfbMs.toFixed(0)} ms) <button class="pill-unpin-btn" id="status-unpin-btn" type="button">Unpin</button>`;
    } else {
      pill.classList.add('warning');
      verdictEl.innerHTML = `<span>Pinned</span> <code>${escapeHtml(pinned)}</code> <button class="pill-unpin-btn" id="status-unpin-btn" type="button">Unpin</button>`;
    }
    pill.title = `Pinned to ${pinned}${canCycle ? ' · Click to switch view' : ''}`;
  } else {
    const baseMs = state.baseline?.ttfbMs ?? 0;
    const current = getCurrentResult();
    const best = getBestResult();

    if (best && current && !current.error) {
      const gain = current.originTtfbMs - best.originTtfbMs;
      if (best.ip !== current.ip && gain >= 8) {
        verdictEl.innerHTML = `${ICONS.globe}<code>${escapeHtml(best.ip)}</code> is <span class="good">${gain.toFixed(0)} ms faster</span> than System DNS (${current.originTtfbMs.toFixed(0)} ms)`;
      } else {
        const over = baseMs > 0 ? current.originTtfbMs - baseMs : 0;
        verdictEl.innerHTML = `${ICONS.globe}System DNS <strong>${current.originTtfbMs.toFixed(0)} ms</strong> is <span class="good">already optimal</span>${baseMs > 0 ? ` (+${over.toFixed(0)} ms over Tokyo)` : ''}`;
      }
    } else if (best) {
      verdictEl.innerHTML = `${ICONS.globe}Fastest edge <code>${escapeHtml(best.ip)}</code> at <span class="good">${best.originTtfbMs.toFixed(1)} ms</span>`;
    } else {
      verdictEl.innerHTML = `${ICONS.globe}<span>${escapeHtml(state.statusText || 'Ready')}</span>`;
    }
    pill.title = canCycle ? 'Showing System DNS · Click to switch view' : '';
  }

  pill.onclick = (e) => {
    const target = e.target as HTMLElement | null;
    if (target?.closest('#status-unpin-btn')) return;
    if (!canCycle) return;
    cycleBottomPillMode();
    renderStatusStrip(actions);
  };

  document.getElementById('status-unpin-btn')?.addEventListener('click', (e) => {
    e.stopPropagation();
    actions.onUnpin();
  });
}
