export function applyWindowsAccentColor(hex: string) {
  if (!hex || !/^#[0-9a-fA-F]{6}$/.test(hex)) return;
  const r = parseInt(hex.slice(1, 3), 16) / 255;
  const g = parseInt(hex.slice(3, 5), 16) / 255;
  const b = parseInt(hex.slice(5, 7), 16) / 255;

  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  let h = 0;
  let s = 0;
  const l = (max + min) / 2;
  if (max !== min) {
    const d = max - min;
    s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
    switch (max) {
      case r:
        h = (g - b) / d + (g < b ? 6 : 0);
        break;
      case g:
        h = (b - r) / d + 2;
        break;
      case b:
        h = (r - g) / d + 4;
        break;
    }
    h *= 60;
  }

  const isDark = window.matchMedia('(prefers-color-scheme: dark)').matches;
  const targetL = isDark ? Math.max(l, 0.65) : Math.min(l, 0.4);
  const hoverL = isDark ? Math.max(targetL - 0.05, 0.52) : Math.min(targetL + 0.06, 0.48);
  const activeL = isDark ? Math.max(targetL - 0.1, 0.46) : Math.min(targetL + 0.11, 0.54);

  const hslToHex = (hue: number, sat: number, lig: number) => {
    const c = (1 - Math.abs(2 * lig - 1)) * sat;
    const x = c * (1 - Math.abs(((hue / 60) % 2) - 1));
    const m = lig - c / 2;
    let r1 = 0;
    let g1 = 0;
    let b1 = 0;
    if (hue < 60) [r1, g1, b1] = [c, x, 0];
    else if (hue < 120) [r1, g1, b1] = [x, c, 0];
    else if (hue < 180) [r1, g1, b1] = [0, c, x];
    else if (hue < 240) [r1, g1, b1] = [0, x, c];
    else if (hue < 300) [r1, g1, b1] = [x, 0, c];
    else [r1, g1, b1] = [c, 0, x];
    const toByte = (v: number) => Math.round(Math.max(0, Math.min(255, (v + m) * 255)));
    const rr = toByte(r1);
    const gg = toByte(g1);
    const bb = toByte(b1);
    return {
      hex: `#${rr.toString(16).padStart(2, '0')}${gg.toString(16).padStart(2, '0')}${bb.toString(16).padStart(2, '0')}`,
      r: rr,
      g: gg,
      b: bb,
    };
  };

  const base = hslToHex(h, s, targetL);
  const hover = hslToHex(h, s, hoverL);
  const active = hslToHex(h, s, activeL);
  const luminance = (0.299 * base.r + 0.587 * base.g + 0.114 * base.b) / 255;

  const root = document.documentElement.style;
  root.setProperty('--accent', base.hex);
  root.setProperty('--accent-hover', hover.hex);
  root.setProperty('--accent-active', active.hex);
  root.setProperty('--accent-text', luminance > 0.58 ? '#000000' : '#ffffff');
  root.setProperty('--accent-soft', `rgba(${base.r}, ${base.g}, ${base.b}, ${isDark ? 0.16 : 0.12})`);
  root.setProperty(
    '--accent-divider',
    luminance > 0.58 ? 'rgba(0, 0, 0, 0.18)' : 'rgba(255, 255, 255, 0.22)'
  );
}
