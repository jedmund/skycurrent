import { ICONS, getBrowserIconUrl } from './icons';
import { escapeHtml, fmtMs } from './ranking';
import { getBestResult, getCurrentResult, state } from './state';
import { AUTO_REFRESH_OPTIONS } from './types';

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

  const primaryRoute =
    (state.routeAlert && !state.routeAlert.isHostsPin
      ? state.activeRoutes.find((r) => r.ip === state.routeAlert?.ip)
      : undefined) ?? state.activeRoutes[0];

  if (primaryRoute) {
    const browserAlert =
      state.routeAlert && !state.routeAlert.isHostsPin && state.routeAlert.ip === primaryRoute.ip
        ? state.routeAlert
        : null;
    const iconUrl = getBrowserIconUrl(primaryRoute.browser);
    const extra =
      state.activeRoutes.length > 1
        ? `<span class="extra-count">+${state.activeRoutes.length - 1}</span>`
        : '';
    const severityCls = browserAlert
      ? browserAlert.severity === 'critical'
        ? 'critical'
        : 'warning'
      : '';
    const labelHtml = browserAlert
      ? `<span>${escapeHtml(browserAlert.pillText || browserAlert.message)}</span>`
      : `<code>${escapeHtml(primaryRoute.ip)}</code>`;
    const tooltip = browserAlert
      ? `${browserAlert.message} — click to inspect`
      : `${primaryRoute.browser.name} is routed to ${primaryRoute.ip} — click to inspect`;

    chunks.push(`
      <button
        class="route-pill ${severityCls}"
        id="active-route-pill"
        type="button"
        title="${escapeHtml(tooltip)}"
      >
        ${iconUrl ? `<img class="row-browser-icon" src="${escapeHtml(iconUrl)}" alt="" />` : ''}
        ${labelHtml}
        ${extra}
      </button>
    `);
  }

  const pinned = state.env?.pinnedIp;
  if (pinned) {
    const pinAlert = state.routeAlert?.isHostsPin ? state.routeAlert : null;
    const critCls = pinAlert?.severity === 'critical' ? 'critical' : '';
    const pinLabel = pinAlert
      ? `<span>${escapeHtml(pinAlert.pillText || pinAlert.message)}</span>`
      : `<span>Pinned</span><code>${escapeHtml(pinned)}</code>`;
    chunks.push(`
      <span class="pin-pill ${critCls}" title="${escapeHtml(pinAlert?.message ?? `Pinned to ${pinned}`)}">
        ${pinLabel}
        <button id="status-unpin-btn" type="button">Unpin</button>
      </span>
    `);
  }

  pillsEl.innerHTML = chunks.join('');

  document.getElementById('active-route-pill')?.addEventListener('click', () => {
    if (primaryRoute) actions.onSelectRow(primaryRoute.ip, true);
  });

  document.getElementById('status-unpin-btn')?.addEventListener('click', () => {
    actions.onUnpin();
  });
}
