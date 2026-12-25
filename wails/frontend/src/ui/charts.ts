import type { LiveSample } from '../lib/types';

export function renderStaticChart(samples: number[], baselineMs: number, isFast: boolean): string {
  if (!samples || samples.length === 0) {
    return `<div class="section-cap"><span>No warm samples</span></div>`;
  }
  const minVal = Math.min(...samples);
  const maxVal = Math.max(...samples);
  const med = [...samples].sort((a, b) => a - b)[Math.floor(samples.length / 2)];
  const jitter = maxVal - minVal;

  const domainMin = Math.max(0, Math.min(minVal, baselineMs || minVal) * 0.85);
  const domainMax = Math.max(maxVal * 1.08, domainMin + 30);
  const w = 280;
  const h = 52;
  const padX = 16;
  const padY = 8;

  const yFor = (v: number) => {
    const ratio = (v - domainMin) / (domainMax - domainMin);
    return h - padY - ratio * (h - padY * 2);
  };

  const baseLineY = baselineMs > 0 ? yFor(baselineMs) : null;
  const step = samples.length > 1 ? (w - padX * 2) / (samples.length - 1) : 0;
  const strokeColor = isFast ? 'var(--good-accent)' : 'var(--accent)';

  const points = samples.map((s, idx) => ({
    x: samples.length === 1 ? w / 2 : padX + idx * step,
    y: yFor(s),
  }));

  const polyline = points.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');

  return `
    <div class="section-cap">
      <span>Warm samples (${samples.length})</span>
      <strong>±${jitter.toFixed(1)} ms jitter</strong>
    </div>
    <svg class="spark-svg" viewBox="0 0 ${w} ${h}" preserveAspectRatio="none">
      ${
        baseLineY !== null && baseLineY >= 2 && baseLineY <= h - 2
          ? `<line x1="0" y1="${baseLineY.toFixed(1)}" x2="${w}" y2="${baseLineY.toFixed(1)}" stroke="var(--stroke-divider)" stroke-dasharray="3 3" stroke-width="1" />`
          : ''
      }
      ${
        points.length > 1
          ? `<polyline fill="none" stroke="${strokeColor}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" opacity="0.75" points="${polyline}" />`
          : ''
      }
      ${points
        .map(
          (p) =>
            `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="3.4" fill="${strokeColor}" />`
        )
        .join('')}
    </svg>
    <div class="chart-stats">
      <span>Min <strong>${minVal.toFixed(0)} ms</strong></span>
      <span>Med <strong>${med.toFixed(0)} ms</strong></span>
      <span>Max <strong>${maxVal.toFixed(0)} ms</strong></span>
    </div>
  `;
}

export function renderLiveSparkline(samples: LiveSample[], baselineMs: number): string {
  const valid = samples.filter((s) => !s.error && s.ttfbMs > 0);
  if (valid.length === 0) {
    return `
      <div class="section-cap">
        <span style="display:inline-flex;align-items:center;gap:6px;"><span class="live-dot"></span>Live monitor · 1.5s</span>
        <strong>Connecting…</strong>
      </div>
      <svg class="spark-svg" viewBox="0 0 280 52"></svg>
      <div class="chart-stats"><span>Warming HTTP/2 stream…</span><span></span></div>
    `;
  }

  const values = valid.map((s) => s.ttfbMs);
  const latest = values[values.length - 1];
  const minVal = Math.min(...values);
  const maxVal = Math.max(...values);
  const avgVal = values.reduce((a, b) => a + b, 0) / values.length;

  const domainMin = Math.max(0, Math.min(minVal, baselineMs || minVal) * 0.85);
  const domainMax = Math.max(maxVal * 1.1, domainMin + 25);
  const w = 280;
  const h = 52;
  const padX = 6;
  const padY = 6;

  const yFor = (v: number) => {
    const ratio = (v - domainMin) / (domainMax - domainMin);
    return h - padY - ratio * (h - padY * 2);
  };

  const maxSlots = 24;
  const step = (w - padX * 2) / (maxSlots - 1);
  const startSlot = Math.max(0, maxSlots - values.length);

  const pts = values.map((v, i) => ({
    x: padX + (startSlot + i) * step,
    y: yFor(v),
  }));

  const linePts = pts.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');
  const areaPath =
    pts.length > 1
      ? `M ${pts[0].x.toFixed(1)} ${h} L ${pts.map((p) => `${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join(' L ')} L ${pts[pts.length - 1].x.toFixed(1)} ${h} Z`
      : '';

  const last = pts[pts.length - 1];
  const baseLineY = baselineMs > 0 ? yFor(baselineMs) : null;

  return `
    <div class="section-cap">
      <span style="display:inline-flex;align-items:center;gap:6px;"><span class="live-dot"></span>Live monitor · ${valid.length} pings</span>
      <strong>${latest.toFixed(1)} ms</strong>
    </div>
    <svg class="spark-svg" viewBox="0 0 ${w} ${h}" preserveAspectRatio="none">
      ${
        baseLineY !== null && baseLineY >= 2 && baseLineY <= h - 2
          ? `<line x1="0" y1="${baseLineY.toFixed(1)}" x2="${w}" y2="${baseLineY.toFixed(1)}" stroke="var(--stroke-divider)" stroke-dasharray="3 3" stroke-width="1" />`
          : ''
      }
      ${areaPath ? `<path d="${areaPath}" fill="var(--good-soft)" />` : ''}
      ${
        pts.length > 1
          ? `<polyline fill="none" stroke="var(--good-accent)" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" points="${linePts}" />`
          : ''
      }
      <circle cx="${last.x.toFixed(1)}" cy="${last.y.toFixed(1)}" r="3.6" fill="var(--good-accent)" />
    </svg>
    <div class="chart-stats">
      <span>Min <strong>${minVal.toFixed(0)} ms</strong></span>
      <span>Avg <strong>${avgVal.toFixed(0)} ms</strong></span>
      <span>Max <strong>${maxVal.toFixed(0)} ms</strong></span>
    </div>
  `;
}
