import type { ProbeResultLike, SortKey } from './types.ts';

export function escapeHtml(str: string): string {
  return str
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export function fmtMs(v: number | undefined | null): string {
  if (!v || v <= 0) return '—';
  return `${v.toFixed(1)} ms`;
}

export function fmtDelta(v: number | undefined | null): string {
  if (v === undefined || v === null || Number.isNaN(v)) return '—';
  const sign = v > 0 ? '+' : '−';
  return `${sign}${Math.abs(v).toFixed(1)} ms`;
}

export function subnetPrefix(ip: string): string {
  const parts = ip.split('.');
  return parts.length === 4 ? `${parts[0]}.${parts[1]}.${parts[2]}` : ip;
}

export function primaryResolverLabel(r: Pick<ProbeResultLike, 'sources'>): string {
  const sources = (r.sources ?? []).filter((s) => !s.startsWith('DoH '));
  const displaySources = sources.length > 0 ? sources : (r.sources ?? []);
  if (displaySources.length === 0) return '—';
  if (displaySources.length === 1) return displaySources[0];
  const two = `${displaySources[0]}, ${displaySources[1]}`;
  return two.length <= 18 && displaySources.length === 2
    ? two
    : `${displaySources[0]} +${displaySources.length - 1}`;
}

export function latencyClass(originMs: number, baselineMs: number): 'fast' | 'normal' | 'slow' {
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

export interface SortOptions {
  sortKey: SortKey;
  sortAsc: boolean;
  sortFavoritesFirst: boolean;
  baselineMs: number;
  favoriteIPs: ReadonlySet<string>;
}

export function sortResults<T extends ProbeResultLike>(list: readonly T[], opts: SortOptions): T[] {
  const cmpMetric = (a: T, b: T): number => {
    if (opts.sortKey === 'favorite') {
      const favA = opts.favoriteIPs.has(a.ip) ? 0 : 1;
      const favB = opts.favoriteIPs.has(b.ip) ? 0 : 1;
      if (favA !== favB) return opts.sortAsc ? favA - favB : favB - favA;
      const errA = Boolean(a.error);
      const errB = Boolean(b.error);
      if (errA !== errB) return errA ? 1 : -1;
      return a.originTtfbMs - b.originTtfbMs;
    }

    if (opts.sortKey === 'ip') {
      const diff = a.ip.localeCompare(b.ip);
      return opts.sortAsc ? diff : -diff;
    }

    if (opts.sortKey === 'location') {
      const diff = (a.location || 'zzz').localeCompare(b.location || 'zzz');
      if (diff !== 0) return opts.sortAsc ? diff : -diff;
      return a.originTtfbMs - b.originTtfbMs;
    }

    if (opts.sortKey === 'resolver') {
      const diff = primaryResolverLabel(a).localeCompare(primaryResolverLabel(b));
      if (diff !== 0) return opts.sortAsc ? diff : -diff;
      return a.originTtfbMs - b.originTtfbMs;
    }

    const errA = Boolean(a.error);
    const errB = Boolean(b.error);
    if (errA !== errB) return errA ? 1 : -1;
    const valFor = (r: T): number => {
      if (opts.sortKey === 'edgePingMs') return r.edgePingMs;
      if (opts.sortKey === 'delta') {
        return opts.baselineMs > 0 ? r.originTtfbMs - opts.baselineMs : r.originTtfbMs;
      }
      return r.originTtfbMs;
    };
    const diff = valFor(a) - valFor(b);
    if (diff !== 0) return opts.sortAsc ? diff : -diff;
    return a.originTtfbMs - b.originTtfbMs;
  };

  return [...list].sort((a, b) => {
    if (opts.sortFavoritesFirst && opts.sortKey !== 'favorite') {
      const favA = opts.favoriteIPs.has(a.ip) ? 0 : 1;
      const favB = opts.favoriteIPs.has(b.ip) ? 0 : 1;
      if (favA !== favB) return favA - favB;
    }
    return cmpMetric(a, b);
  });
}

export interface FilterOptions extends SortOptions {
  hideSimilar: boolean;
  pinnedIP: string;
  activeBrowserIPs: ReadonlySet<string>;
}

/** Adds or replaces a node's result, including with a failure. For scans, so a node that went down shows it. */
export function replaceResult<T extends ProbeResultLike>(results: T[], res: T): T[] {
  return results.some((r) => r.ip === res.ip)
    ? results.map((r) => (r.ip === res.ip ? res : r))
    : [...results, res];
}

/** Adds or replaces a node's result. A failed re-test doesn't replace an earlier good one. */
export function mergeResult<T extends ProbeResultLike>(results: T[], res: T): T[] {
  const old = results.find((r) => r.ip === res.ip);
  if (!old) return [...results, res];
  if (res.error && !old.error) return results;
  return results.map((r) => (r === old ? res : r));
}

export function filterVisibleResults<T extends ProbeResultLike>(
  list: readonly T[],
  opts: FilterOptions
): T[] {
  const sorted = sortResults(list, opts);
  if (!opts.hideSimilar) return sorted;

  // Keep the fastest node per /24 whatever the sort order, plus any the user is using or tracking.
  const rank = (r: T) => (r.error ? Infinity : r.originTtfbMs);
  const fastest = new Map<string, T>();
  for (const r of list) {
    const key = subnetPrefix(r.ip);
    const kept = fastest.get(key);
    if (!kept || rank(r) < rank(kept)) fastest.set(key, r);
  }
  return sorted.filter(
    (r) =>
      fastest.get(subnetPrefix(r.ip)) === r ||
      r.isCurrent ||
      r.ip === opts.pinnedIP ||
      opts.favoriteIPs.has(r.ip) ||
      opts.activeBrowserIPs.has(r.ip)
  );
}
