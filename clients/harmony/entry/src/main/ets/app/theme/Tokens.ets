export class Palette {
  readonly bg: string;
  readonly bgElevated: string;
  readonly textPrimary: string;
  readonly textSecondary: string;
  readonly textTertiary: string;
  readonly hairline: string;
  readonly accent: string;
  readonly accentOnBg: string;
  readonly ok: string;
  readonly warn: string;
  readonly danger: string;
  readonly offline: string;

  constructor(bg: string, bgElevated: string, textPrimary: string, textSecondary: string, textTertiary: string,
    hairline: string, accent: string, accentOnBg: string, ok: string, warn: string, danger: string, offline: string) {
    this.bg = bg;
    this.bgElevated = bgElevated;
    this.textPrimary = textPrimary;
    this.textSecondary = textSecondary;
    this.textTertiary = textTertiary;
    this.hairline = hairline;
    this.accent = accent;
    this.accentOnBg = accentOnBg;
    this.ok = ok;
    this.warn = warn;
    this.danger = danger;
    this.offline = offline;
  }
}

export const LIGHT: Palette = new Palette(
  '#FAFAFA', '#FFFFFF', '#1A1A1A', '#6B6B6B', '#9C9C9C', '#E5E5E5',
  '#3B6EA5', '#FFFFFF', '#3D8B6D', '#B08A3E', '#B05454', '#9C9C9C');

export const DARK: Palette = new Palette(
  '#141414', '#1E1E1E', '#E8E8E8', '#A0A0A0', '#6E6E6E', '#2E2E2E',
  '#6E97C4', '#0F1B28', '#63A98B', '#C9A55C', '#C47A7A', '#6E6E6E');

export function tileAlpha(dark: boolean): number {
  return dark ? 0.20 : 0.12;
}

export function withAlpha(color: string, alpha: number): string {
  const value: number = Math.round(Math.max(0, Math.min(1, alpha)) * 255);
  const hex: string = value < 16 ? `0${value.toString(16)}` : value.toString(16);
  return `#${hex.toUpperCase()}${color.startsWith('#') ? color.substring(1) : color}`;
}

export class TypeScale {
  private static readonly BASE_TITLE: number = 20;
  private static readonly BASE_HEADLINE: number = 17;
  private static readonly BASE_BODY: number = 15;
  private static readonly BASE_CAPTION: number = 13;
  private static readonly BASE_FOOTNOTE: number = 12;

  static title: number = TypeScale.BASE_TITLE;
  static headline: number = TypeScale.BASE_HEADLINE;
  static body: number = TypeScale.BASE_BODY;
  static caption: number = TypeScale.BASE_CAPTION;
  static footnote: number = TypeScale.BASE_FOOTNOTE;

  static uiScale(shortSideVp: number): number {
    if (shortSideVp <= 0) {
      return 1;
    }
    const factor: number = shortSideVp / 420;
    return Math.max(1, Math.min(1.25, factor));
  }

  static applyScale(factor: number): void {
    TypeScale.title = Math.round(TypeScale.BASE_TITLE * factor);
    TypeScale.headline = Math.round(TypeScale.BASE_HEADLINE * factor);
    TypeScale.body = Math.round(TypeScale.BASE_BODY * factor);
    const quiet: number = 1 + (factor - 1) * 0.6;
    TypeScale.caption = Math.round(TypeScale.BASE_CAPTION * quiet);
    TypeScale.footnote = Math.round(TypeScale.BASE_FOOTNOTE * quiet);
  }

  static line(size: number): number {
    return Math.round(size * 1.4);
  }
}

export class Metrics {
  private static readonly BASE_RADIUS_CARD: number = 14;
  private static readonly BASE_RADIUS_CONTROL: number = 10;
  private static readonly BASE_RADIUS_ICON: number = 12;
  private static readonly BASE_GAP_S: number = 8;
  private static readonly BASE_GAP_M: number = 16;
  private static readonly BASE_GAP_L: number = 24;
  private static readonly BASE_GAP_XL: number = 32;
  private static readonly BASE_PAGE_MARGIN: number = 16;
  private static readonly BASE_ROW_NODE: number = 64;
  private static readonly BASE_ROW_APP: number = 72;
  private static readonly BASE_ROW_SETTINGS: number = 52;
  private static readonly BASE_ICON_TILE: number = 40;
  private static readonly BASE_ICON_TILE_SMALL: number = 28;

  static radiusCard: number = Metrics.BASE_RADIUS_CARD;
  static radiusControl: number = Metrics.BASE_RADIUS_CONTROL;
  static radiusPill: number = 100;
  static radiusIcon: number = Metrics.BASE_RADIUS_ICON;

  static gapS: number = Metrics.BASE_GAP_S;
  static gapM: number = Metrics.BASE_GAP_M;
  static gapL: number = Metrics.BASE_GAP_L;
  static gapXL: number = Metrics.BASE_GAP_XL;

  static pageMargin: number = Metrics.BASE_PAGE_MARGIN;
  static contentMaxWidth: number = 720;

  static rowNode: number = Metrics.BASE_ROW_NODE;
  static rowApp: number = Metrics.BASE_ROW_APP;
  static rowSettings: number = Metrics.BASE_ROW_SETTINGS;

  static hairline: number = 0.5;
  static iconTile: number = Metrics.BASE_ICON_TILE;
  static iconTileSmall: number = Metrics.BASE_ICON_TILE_SMALL;

  static applyScale(factor: number): void {
    const grown: (base: number) => number = (base: number): number => Math.round(base * factor);
    Metrics.radiusCard = grown(Metrics.BASE_RADIUS_CARD);
    Metrics.radiusControl = grown(Metrics.BASE_RADIUS_CONTROL);
    Metrics.radiusIcon = grown(Metrics.BASE_RADIUS_ICON);
    Metrics.gapS = grown(Metrics.BASE_GAP_S);
    Metrics.gapM = grown(Metrics.BASE_GAP_M);
    Metrics.gapL = grown(Metrics.BASE_GAP_L);
    Metrics.gapXL = grown(Metrics.BASE_GAP_XL);
    Metrics.pageMargin = grown(Metrics.BASE_PAGE_MARGIN);
    Metrics.rowNode = grown(Metrics.BASE_ROW_NODE);
    Metrics.rowApp = grown(Metrics.BASE_ROW_APP);
    Metrics.rowSettings = grown(Metrics.BASE_ROW_SETTINGS);
    Metrics.iconTile = grown(Metrics.BASE_ICON_TILE);
    Metrics.iconTileSmall = grown(Metrics.BASE_ICON_TILE_SMALL);
  }

  static readonly overlayShadow: ShadowOptions = { radius: 24, color: 'rgba(0,0,0,0.08)', offsetX: 0, offsetY: 8 };
  static readonly overlayShadowDark: ShadowOptions = { radius: 24, color: 'rgba(0,0,0,0.32)', offsetX: 0, offsetY: 8 };
}

export const MONO_FAMILY: string = 'monospace';
