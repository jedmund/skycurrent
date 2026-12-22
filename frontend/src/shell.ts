import { closeContextMenu } from './contextMenu';
import { ICONS } from './icons';
import { getSelectedResult, getVisibleResults, state } from './state';
import type { FilterMode } from './types';

export interface ShellActions {
  onTriggerScan: () => void;
  onScanContextMenu: (x: number, y: number) => void;
  onOpenCustomDialog: () => void;
  onCloseCustomDialog: () => void;
  onSubmitCustomIP: () => void;
  onOpenSettings: () => void;
  onCloseSettings: () => void;
  onToggleInspector: () => void;
  onFilterModeChange: (mode: FilterMode) => void;
  onToggleLive: (ip: string) => void;
  onSelectRow: (ip: string, openInspector?: boolean) => void;
  onQuit: () => void;
}

export function mountShell(actions: ShellActions) {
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

    <div class="dialog-backdrop" id="settings-dialog-backdrop">
      <div class="content-dialog" role="dialog" aria-modal="true" aria-labelledby="settings-dialog-title">
        <div class="dialog-body" id="settings-dialog-body"></div>
        <div class="dialog-footer">
          <button class="fluent-btn accent" id="settings-close-btn" type="button">Done</button>
        </div>
      </div>
    </div>

    <div class="ctx-menu" id="ctx-menu" role="menu"></div>
  `;

  document.getElementById('scan-btn')?.addEventListener('click', () => actions.onTriggerScan());
  document.getElementById('scan-btn')?.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    e.stopPropagation();
    actions.onScanContextMenu(e.clientX, e.clientY);
  });

  document.getElementById('custom-ip-btn')?.addEventListener('click', () => actions.onOpenCustomDialog());
  document.getElementById('settings-btn')?.addEventListener('click', () => actions.onOpenSettings());
  document.getElementById('toggle-inspector-btn')?.addEventListener('click', () => actions.onToggleInspector());

  document.getElementById('seg-all')?.addEventListener('click', () => actions.onFilterModeChange('all'));
  document.getElementById('seg-clusters')?.addEventListener('click', () => actions.onFilterModeChange('clusters'));

  document.getElementById('custom-ip-cancel')?.addEventListener('click', () => actions.onCloseCustomDialog());
  document.getElementById('custom-dialog-backdrop')?.addEventListener('click', (e) => {
    if (e.target === e.currentTarget) actions.onCloseCustomDialog();
  });
  document.getElementById('custom-ip-form')?.addEventListener('submit', (e) => {
    e.preventDefault();
    actions.onSubmitCustomIP();
  });

  document.getElementById('settings-close-btn')?.addEventListener('click', () => actions.onCloseSettings());
  document.getElementById('settings-dialog-backdrop')?.addEventListener('click', (e) => {
    if (e.target === e.currentTarget) actions.onCloseSettings();
  });

  document.addEventListener('click', (e) => {
    const target = e.target as HTMLElement | null;
    if (!target?.closest('#ctx-menu')) closeContextMenu();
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
  bindKeyboardShortcuts(actions);
}

function bindKeyboardShortcuts(actions: ShellActions) {
  window.addEventListener('keydown', (e) => {
    const isMod = state.env?.platform === 'darwin' ? e.metaKey : e.ctrlKey;
    const key = e.key.toLowerCase();

    if (e.key === 'Escape') {
      closeContextMenu();
      if (state.customDialogOpen) {
        actions.onCloseCustomDialog();
        return;
      }
      if (state.settingsOpen) {
        actions.onCloseSettings();
        return;
      }
      if (state.moreMenuOpen || state.launchMenuOpen) {
        state.moreMenuOpen = false;
        state.launchMenuOpen = false;
        document.getElementById('more-flyout')?.classList.remove('open');
        document.getElementById('launch-flyout')?.classList.remove('open');
        return;
      }
      if (state.inspectorOpen) actions.onToggleInspector();
      return;
    }

    if (isMod && key === ',') {
      e.preventDefault();
      if (state.settingsOpen) actions.onCloseSettings();
      else actions.onOpenSettings();
      return;
    }

    if (isMod && key === 'r') {
      e.preventDefault();
      actions.onTriggerScan();
      return;
    }

    if (isMod && e.shiftKey && key === 'i') {
      e.preventDefault();
      actions.onOpenCustomDialog();
      return;
    }

    if (isMod && !e.shiftKey && key === 'i') {
      e.preventDefault();
      actions.onToggleInspector();
      return;
    }

    if (isMod && key === 'q') {
      e.preventDefault();
      actions.onQuit();
      return;
    }

    if (isMod && key === 'l') {
      e.preventDefault();
      const sel = getSelectedResult();
      if (sel) actions.onToggleLive(sel.ip);
      return;
    }

    if (state.customDialogOpen || state.settingsOpen) return;
    const activeTag = document.activeElement?.tagName;
    if (activeTag === 'INPUT' || activeTag === 'SELECT' || activeTag === 'TEXTAREA') return;

    if (e.key === 'Enter' && state.selectedIP && !state.inspectorOpen) {
      e.preventDefault();
      actions.onToggleInspector();
      return;
    }

    if (e.key === 'ArrowDown' || e.key === 'j' || e.key === 'ArrowUp' || e.key === 'k') {
      const rows = getVisibleResults();
      if (rows.length === 0) return;
      e.preventDefault();
      const idx = rows.findIndex((r) => r.ip === state.selectedIP);
      const delta = e.key === 'ArrowDown' || e.key === 'j' ? 1 : -1;
      const nextIdx = Math.max(0, Math.min(rows.length - 1, idx === -1 ? 0 : idx + delta));
      actions.onSelectRow(rows[nextIdx].ip);
      document
        .querySelector(`tr[data-ip="${CSS.escape(rows[nextIdx].ip)}"]`)
        ?.scrollIntoView({ block: 'nearest' });
    }
  });
}
