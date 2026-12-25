import assert from 'node:assert/strict';
import test from 'node:test';
import {
  escapeHtml,
  filterVisibleResults,
  fmtDelta,
  latencyClass,
  mergeResult,
  primaryResolverLabel,
  replaceResult,
  sortResults,
} from './ranking.ts';
import type { ProbeResultLike } from './types.ts';

function row(partial: Partial<ProbeResultLike> & { ip: string }): ProbeResultLike {
  return {
    isCurrent: false,
    isPinned: false,
    edgePingMs: 10,
    originTtfbMs: 130,
    sources: ['Quad9'],
    ...partial,
  };
}

test('sortResults puts favorites first when sortFavoritesFirst is enabled', () => {
  const rows = [
    row({ ip: '23.10.1.1', originTtfbMs: 115 }),
    row({ ip: '23.10.1.2', originTtfbMs: 145 }),
    row({ ip: '23.10.1.3', originTtfbMs: 120 }),
  ];

  const sorted = sortResults(rows, {
    sortKey: 'originTtfbMs',
    sortAsc: true,
    sortFavoritesFirst: true,
    baselineMs: 105,
    favoriteIPs: new Set(['23.10.1.2']),
  });

  assert.deepEqual(
    sorted.map((r) => r.ip),
    ['23.10.1.2', '23.10.1.1', '23.10.1.3']
  );
});

test('sortResults sorts by favorite column with Origin TTFB tie-breaker', () => {
  const rows = [
    row({ ip: '23.10.1.1', originTtfbMs: 115 }),
    row({ ip: '23.10.1.2', originTtfbMs: 150 }),
    row({ ip: '23.10.1.3', originTtfbMs: 130 }),
  ];

  const sorted = sortResults(rows, {
    sortKey: 'favorite',
    sortAsc: true,
    sortFavoritesFirst: false,
    baselineMs: 105,
    favoriteIPs: new Set(['23.10.1.2', '23.10.1.3']),
  });

  assert.deepEqual(
    sorted.map((r) => r.ip),
    ['23.10.1.3', '23.10.1.2', '23.10.1.1']
  );
});

test('filterVisibleResults dedupes /24 while preserving pinned, favorite, and active IPs', () => {
  const rows = [
    row({ ip: '23.10.1.1', originTtfbMs: 115 }),
    row({ ip: '23.10.1.2', originTtfbMs: 140 }),
    row({ ip: '23.10.1.3', originTtfbMs: 160 }),
    row({ ip: '23.10.1.4', originTtfbMs: 175 }),
    row({ ip: '23.10.2.1', originTtfbMs: 125 }),
  ];

  const visible = filterVisibleResults(rows, {
    sortKey: 'originTtfbMs',
    sortAsc: true,
    sortFavoritesFirst: false,
    baselineMs: 105,
    hideSimilar: true,
    pinnedIP: '23.10.2.1',
    favoriteIPs: new Set(['23.10.1.2']),
    activeBrowserIPs: new Set(['23.10.1.4']),
  });

  assert.deepEqual(
    visible.map((r) => r.ip),
    ['23.10.1.1', '23.10.2.1', '23.10.1.2', '23.10.1.4']
  );
});

test('hiding similar nodes keeps the fastest per /24 when sorted slowest first', () => {
  const rows = [
    row({ ip: '23.10.1.1', originTtfbMs: 0, error: 'timeout' }),
    row({ ip: '23.10.1.2', originTtfbMs: 115 }),
    row({ ip: '23.10.1.3', originTtfbMs: 160 }),
    row({ ip: '23.10.1.4', originTtfbMs: 170, isCurrent: true }),
  ];

  const visible = filterVisibleResults(rows, {
    sortKey: 'originTtfbMs',
    sortAsc: false,
    sortFavoritesFirst: false,
    baselineMs: 105,
    hideSimilar: true,
    pinnedIP: '',
    favoriteIPs: new Set(),
    activeBrowserIPs: new Set(),
  });

  assert.deepEqual(
    visible.map((r) => r.ip),
    ['23.10.1.4', '23.10.1.2']
  );
});

test('mergeResult keeps the last good result when a re-test fails', () => {
  const good = row({ ip: '23.10.1.1', originTtfbMs: 115 });
  const failed = row({ ip: '23.10.1.1', originTtfbMs: 0, error: 'timeout' });
  const fresh = row({ ip: '23.10.1.1', originTtfbMs: 121 });

  assert.deepEqual(mergeResult([good], failed), [good]);
  assert.deepEqual(mergeResult([good], fresh), [fresh]);
  assert.deepEqual(mergeResult([failed], fresh), [fresh]);
  assert.deepEqual(mergeResult([], failed), [failed]);
});

test('replaceResult shows a node that went down', () => {
  const good = row({ ip: '23.10.1.1', originTtfbMs: 115 });
  const failed = row({ ip: '23.10.1.1', originTtfbMs: 0, error: 'timeout' });

  assert.deepEqual(replaceResult([good], failed), [failed]);
  assert.deepEqual(replaceResult([], good), [good]);
});

test('formatting and latency tier helpers', () => {
  assert.equal(latencyClass(130, 105), 'fast');
  assert.equal(latencyClass(160, 105), 'normal');
  assert.equal(latencyClass(200, 105), 'slow');
  assert.equal(fmtDelta(12.34), '+12.3 ms');
  assert.equal(fmtDelta(-5.2), '−5.2 ms');
  assert.equal(escapeHtml('<script>"a&b"</script>'), '&lt;script&gt;&quot;a&amp;b&quot;&lt;/script&gt;');
  assert.equal(primaryResolverLabel({ sources: ['Quad9', 'DoH Tokyo'] }), 'Quad9');
  assert.equal(primaryResolverLabel({ sources: ['Quad9', 'Google DNS', 'Cloudflare'] }), 'Quad9 +2');
});
