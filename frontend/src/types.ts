export interface ScanProgress {
  phase: string;
  completed: number;
  total: number;
  message: string;
}

export interface LiveSample {
  ip: string;
  ttfbMs: number;
  edgePingMs: number;
  timestamp: string;
  seq: number;
  error?: string;
}

export type SortKey =
  | 'ip'
  | 'favorite'
  | 'location'
  | 'resolver'
  | 'edgePingMs'
  | 'originTtfbMs'
  | 'delta';

export type FilterMode = 'all' | 'clusters';
export type ColumnId =
  | 'ip'
  | 'favorite'
  | 'location'
  | 'resolver'
  | 'edge'
  | 'originTtfb'
  | 'vsTokyo';

export interface ColumnDef {
  id: ColumnId;
  label: string;
  headerText: string;
  sortKey: SortKey;
  alwaysVisible?: boolean;
  align?: 'left' | 'center' | 'right';
  width: string;
}

export interface ProbeResultLike {
  ip: string;
  sources?: string[];
  isCurrent: boolean;
  isPinned: boolean;
  location?: string;
  edgePingMs: number;
  originTtfbMs: number;
  error?: string;
}

export const TABLE_COLUMNS: ColumnDef[] = [
  { id: 'favorite', label: 'Favorite', headerText: '', sortKey: 'favorite', align: 'center', width: '34px' },
  { id: 'ip', label: 'Akamai Edge', headerText: 'Akamai Edge', sortKey: 'ip', alwaysVisible: true, align: 'left', width: '25%' },
  { id: 'location', label: 'Location', headerText: 'Location', sortKey: 'location', align: 'left', width: '16%' },
  { id: 'resolver', label: 'Resolver', headerText: 'Resolver', sortKey: 'resolver', align: 'left', width: '16%' },
  { id: 'edge', label: 'Edge', headerText: 'Edge', sortKey: 'edgePingMs', align: 'right', width: '11%' },
  { id: 'originTtfb', label: 'Origin TTFB', headerText: 'Origin TTFB', sortKey: 'originTtfbMs', align: 'right', width: '14%' },
  { id: 'vsTokyo', label: 'vs Tokyo', headerText: 'vs Tokyo', sortKey: 'delta', align: 'right', width: '13%' },
];

export const AUTO_REFRESH_OPTIONS: { seconds: number; label: string; short: string | null }[] = [
  { seconds: 0, label: 'Off', short: null },
  { seconds: 60, label: 'Every 1 minute', short: '1m' },
  { seconds: 120, label: 'Every 2 minutes', short: '2m' },
  { seconds: 300, label: 'Every 5 minutes', short: '5m' },
  { seconds: 600, label: 'Every 10 minutes', short: '10m' },
  { seconds: 900, label: 'Every 15 minutes', short: '15m' },
  { seconds: 1800, label: 'Every 30 minutes', short: '30m' },
];

export const RESOLVER_IPS: Record<string, { addr: string; dohFriendly?: boolean }> = {
  'Google DNS': { addr: '8.8.8.8', dohFriendly: true },
  Cloudflare: { addr: '1.1.1.1', dohFriendly: true },
  Quad9: { addr: '9.9.9.9', dohFriendly: true },
  OpenDNS: { addr: '208.67.222.222', dohFriendly: true },
  Level3: { addr: '4.2.2.1' },
  AdGuard: { addr: '94.140.14.14', dohFriendly: true },
  ControlD: { addr: '76.76.2.0', dohFriendly: true },
  Quad101: { addr: '101.101.101.101' },
  CleanBrowsing: { addr: '185.228.168.9', dohFriendly: true },
  Verisign: { addr: '64.6.64.6' },
};
