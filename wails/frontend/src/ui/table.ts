import type { main } from '../../wailsjs/go/models';
import { showContextMenu, type ContextMenuItem } from './contextMenu';
import { ICONS, getBrowserIconUrl } from './icons';
import {
  escapeHtml,
  fmtDelta,
  fmtMs,
  latencyClass,
  primaryResolverLabel,
} from '../lib/ranking';
import {
  activeBrowsersForIP,
  getBestResult,
  getDefaultBrowser,
  getVisibleColumns,
  getVisibleResults,
  isColumnVisible,
  isFavoriteIP,
  saveHiddenColumns,
  saveHideSimilar,
  saveSortFavoritesFirst,
  state,
} from '../lib/state';
import { AUTO_REFRESH_OPTIONS, TABLE_COLUMNS, type SortKey } from '../lib/types';

export interface TableActions {
  onSelectRow: (ip: string, openInspector?: boolean) => void;
  onToggleFavorite: (ip: string) => void;
  onTriggerScan: () => void;
  onSetAutoRefresh: (seconds: number) => void;
  onLaunchBrowser: (browserId: string, ip: string) => void;
  onRetest: (row: main.ProbeResult) => void;
  onCopyFlag: (ip: string) => void;
  onPin: (ip: string) => void;
  onUnpin: () => void;
  onSettingsSync: () => void;
}

export function openAutoRefreshContextMenu(x: number, y: number, actions: TableActions) {
  const items: ContextMenuItem[] = [
    {
      label: state.scanning ? 'Scanning…' : 'Scan Now',
      disabled: state.scanning,
      onSelect: () => actions.onTriggerScan(),
    },
    { type: 'separator' },
    { type: 'header', label: 'Auto-Refresh Nodes' },
    ...AUTO_REFRESH_OPTIONS.map((opt) => ({
      label: opt.label,
      checked: state.autoRefreshSeconds === opt.seconds,
      onSelect: () => actions.onSetAutoRefresh(opt.seconds),
    })),
  ];
  showContextMenu(x, y, items);
}

function openColumnsContextMenu(x: number, y: number, actions: TableActions) {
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
        renderTableHead(actions);
        renderTable(actions);
      },
    })),
    { type: 'separator' },
    {
      label: 'Show Favorites First',
      checked: state.sortFavoritesFirst,
      onSelect: () => {
        state.sortFavoritesFirst = !state.sortFavoritesFirst;
        saveSortFavoritesFirst(state.sortFavoritesFirst);
        renderTable(actions);
        actions.onSettingsSync();
      },
    },
    {
      label: 'Hide Similar Nodes',
      checked: state.hideSimilar,
      onSelect: () => {
        state.hideSimilar = !state.hideSimilar;
        saveHideSimilar(state.hideSimilar);
        renderTable(actions);
      },
    },
    {
      label: 'Reset Columns',
      disabled: state.hiddenColumns.length === 0,
      onSelect: () => {
        state.hiddenColumns = [];
        saveHiddenColumns([]);
        renderTableHead(actions);
        renderTable(actions);
      },
    },
  ];
  showContextMenu(x, y, items);
}

function openRowContextMenu(x: number, y: number, ip: string, actions: TableActions) {
  const row = state.results.find((r) => r.ip === ip);
  if (!row) return;
  const fav = isFavoriteIP(ip);
  const pinned = (state.env?.pinnedIp ?? '') === ip;
  const defaultBrowser = getDefaultBrowser();
  const isLinux = state.env?.platform === 'linux';

  const items: ContextMenuItem[] = [
    {
      label: fav ? 'Remove from Favorites' : 'Add to Favorites',
      onSelect: () => actions.onToggleFavorite(ip),
    },
    {
      label: 'Show Favorites First',
      checked: state.sortFavoritesFirst,
      onSelect: () => {
        state.sortFavoritesFirst = !state.sortFavoritesFirst;
        saveSortFavoritesFirst(state.sortFavoritesFirst);
        renderTable(actions);
        actions.onSettingsSync();
      },
    },
    { type: 'separator' },
  ];

  if (defaultBrowser) {
    items.push({
      label: `Launch in ${defaultBrowser.name}`,
      onSelect: () => {
        actions.onSelectRow(ip);
        actions.onLaunchBrowser(defaultBrowser.id, ip);
      },
    });
  }

  items.push(
    {
      label: 'Retest 5×',
      disabled: state.scanning || Boolean(state.retestingIP),
      onSelect: () => {
        actions.onSelectRow(ip);
        actions.onRetest(row);
      },
    },
    {
      label: 'Copy Launch Flag',
      onSelect: () => actions.onCopyFlag(ip),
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
        if (pinned) actions.onUnpin();
        else actions.onPin(ip);
      },
    }
  );

  showContextMenu(x, y, items);
}

export function renderTableHead(actions: TableActions) {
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
    openColumnsContextMenu(e.clientX, e.clientY, actions);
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
      renderTableHead(actions);
      renderTable(actions);
    });
  });
}

export function renderTable(actions: TableActions) {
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
            <div style="font-weight:600; color:var(--text-primary); margin-bottom:4px;">No Akamai nodes scanned yet</div>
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
      if (ip) actions.onToggleFavorite(ip);
    });
    btn.addEventListener('dblclick', (e) => {
      e.stopPropagation();
    });
  });

  tbody.querySelectorAll<HTMLTableRowElement>('tr[data-ip]').forEach((row) => {
    row.addEventListener('click', () => {
      const ip = row.dataset.ip;
      if (ip) actions.onSelectRow(ip);
    });
    row.addEventListener('dblclick', () => {
      const ip = row.dataset.ip;
      if (ip) actions.onSelectRow(ip, true);
    });
    row.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      e.stopPropagation();
      const ip = row.dataset.ip;
      if (ip) openRowContextMenu(e.clientX, e.clientY, ip, actions);
    });
  });
}

export function syncSelectedRow() {
  const tbody = document.getElementById('pop-tbody');
  if (!tbody) return;
  tbody.querySelectorAll<HTMLTableRowElement>('tr[data-ip]').forEach((row) => {
    row.classList.toggle('selected', row.dataset.ip === state.selectedIP);
  });
}
