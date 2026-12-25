import { ICONS, getBrowserIconUrl } from './icons';
import { escapeHtml } from '../lib/ranking';
import { getDefaultBrowser, saveSortFavoritesFirst, state } from '../lib/state';
import { AUTO_REFRESH_OPTIONS } from '../lib/types';

export interface SettingsActions {
  onSetDefaultBrowser: (browserId: string) => void;
  onSetLaunchAtLogin: (enabled: boolean) => void;
  onSetHideFlagBanner: (hide: boolean) => void;
  onSetAutoRefresh: (seconds: number) => void;
  onToggleFavorite: (ip: string) => void;
  onClearFavorites: () => void;
  onRemoveCustomIP: (ip: string) => void;
  onClearBrowserOverride: (browserId: string) => void;
  onSortOrderChanged: () => void;
}

export function renderCustomDialog() {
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

export function renderSettingsDialog(actions: SettingsActions) {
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
      : `<div class="settings-empty">No browsers are currently running with a SkyCurrent node override.</div>`;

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
          : `<div class="settings-empty">No favorite edge nodes. Click the star next to any node to keep it in the list.</div>`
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
          <span>Auto-refresh nodes</span>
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
      <p class="dialog-desc">Shown on the primary Launch button. Use the dropdown arrow next to Launch to open a node in another browser without changing your default.</p>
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
        actions.onSetDefaultBrowser(id);
      }
    });
  });

  document.getElementById('select-auto-refresh')?.addEventListener('change', (e) => {
    const seconds = Number((e.target as HTMLSelectElement).value) || 0;
    actions.onSetAutoRefresh(seconds);
  });

  document.getElementById('toggle-favorites-first')?.addEventListener('change', (e) => {
    state.sortFavoritesFirst = (e.target as HTMLInputElement).checked;
    saveSortFavoritesFirst(state.sortFavoritesFirst);
    actions.onSortOrderChanged();
  });

  document.getElementById('clear-favorites-btn')?.addEventListener('click', () => {
    actions.onClearFavorites();
  });

  body.querySelectorAll<HTMLButtonElement>('[data-remove-favorite-ip]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const ip = btn.dataset.removeFavoriteIp;
      if (ip) actions.onToggleFavorite(ip);
    });
  });

  document.getElementById('toggle-launch-login')?.addEventListener('change', (e) => {
    actions.onSetLaunchAtLogin((e.target as HTMLInputElement).checked);
  });

  document.getElementById('toggle-hide-banner')?.addEventListener('change', (e) => {
    actions.onSetHideFlagBanner((e.target as HTMLInputElement).checked);
  });

  body.querySelectorAll<HTMLButtonElement>('[data-remove-custom-ip]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const ip = btn.dataset.removeCustomIp;
      if (ip) actions.onRemoveCustomIP(ip);
    });
  });

  body.querySelectorAll<HTMLButtonElement>('[data-reset-browser]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.resetBrowser;
      if (id) actions.onClearBrowserOverride(id);
    });
  });
}
