import { ICONS } from './icons';
import { escapeHtml } from '../lib/ranking';
import { state } from '../lib/state';

export interface ContextMenuItem {
  type?: 'item' | 'separator' | 'header';
  label?: string;
  checked?: boolean;
  disabled?: boolean;
  danger?: boolean;
  onSelect?: () => void;
}

export function closeContextMenu() {
  const menu = document.getElementById('ctx-menu');
  if (menu) {
    menu.classList.remove('open');
    menu.innerHTML = '';
  }
}

export function showContextMenu(x: number, y: number, items: ContextMenuItem[]) {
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
