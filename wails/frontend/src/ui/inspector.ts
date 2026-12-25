import type { main } from '../../wailsjs/go/models';
import { renderLiveSparkline, renderStaticChart } from './charts';
import { ICONS, getBrowserIconUrl } from './icons';
import { escapeHtml, fmtDelta, fmtMs, latencyClass, subnetPrefix } from '../lib/ranking';
import {
  activeBrowsersForIP,
  getBestResult,
  getCurrentResult,
  getDefaultBrowser,
  getSelectedResult,
  isFavoriteIP,
  state,
} from '../lib/state';
import { RESOLVER_IPS } from '../lib/types';

export interface InspectorActions {
  onToggleFavorite: (ip: string) => void;
  onToggleLive: (ip: string) => void;
  onRetest: (sel: main.ProbeResult) => void;
  onCopyFlag: (ip: string) => void;
  onPin: (ip: string) => void;
  onUnpin: () => void;
  onRemoveCustomIP: (ip: string) => void;
  onLaunchBrowser: (browserId: string, ip: string) => void;
  onClearBrowserOverride: (browserId: string) => void;
  onOpenSettings: () => void;
}

export function renderDetailsCard(sel: main.ProbeResult): string {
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

export function renderInspector(actions: InspectorActions) {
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
  if (isLive) badge += `<span class="fluent-badge best">Live</span>`;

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
  const basePct = baseMs > 0 ? Math.min(98, Math.max(2, (baseMs / scaleMax) * 100)) : null;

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
    actions.onToggleFavorite(sel.ip);
  });

  document.getElementById('live-toggle-btn')?.addEventListener('click', () => {
    actions.onToggleLive(sel.ip);
  });

  document.getElementById('retest-btn')?.addEventListener('click', () => {
    actions.onRetest(sel);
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
    actions.onCopyFlag(sel.ip);
  });

  document.getElementById('pin-btn')?.addEventListener('click', () => {
    state.moreMenuOpen = false;
    document.getElementById('more-flyout')?.classList.remove('open');
    if (isPinned) actions.onUnpin();
    else actions.onPin(sel.ip);
  });

  document.getElementById('alert-unpin-btn')?.addEventListener('click', () => {
    actions.onUnpin();
  });

  document.getElementById('remove-custom-btn')?.addEventListener('click', () => {
    state.moreMenuOpen = false;
    document.getElementById('more-flyout')?.classList.remove('open');
    actions.onRemoveCustomIP(sel.ip);
  });

  pane.querySelectorAll<HTMLButtonElement>('[data-reset-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.resetBrowser;
      state.launchMenuOpen = false;
      document.getElementById('launch-flyout')?.classList.remove('open');
      if (id) actions.onClearBrowserOverride(id);
    });
  });

  document.getElementById('launch-browser-btn')?.addEventListener('click', () => {
    if (defaultBrowser) {
      actions.onLaunchBrowser(defaultBrowser.id, sel.ip);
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
        actions.onLaunchBrowser(browserId, sel.ip);
      }
    });
  });

  document.getElementById('flyout-open-settings')?.addEventListener('click', () => {
    state.launchMenuOpen = false;
    actions.onOpenSettings();
  });
}
