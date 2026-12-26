import { Palette, LIGHT, DARK, Metrics, TypeScale, withAlpha, tileAlpha, MONO_FAMILY } from '../theme/Tokens';
import { AppState, NodeStatus } from '../../core/model/Models';

export const SCREEN_FADE: TransitionEffect = TransitionEffect.OPACITY
  .animation({ duration: 220, curve: Curve.EaseInOut });

export function palette(dark: boolean): Palette {
  return dark ? DARK : LIGHT;
}

export function nodeTone(status: NodeStatus, dark: boolean): string {
  const colors = palette(dark);
  if (status === NodeStatus.OnlineLan) {
    return colors.ok;
  }
  if (status === NodeStatus.OnlineTunnel) {
    return colors.accent;
  }
  if (status === NodeStatus.PendingApproval) {
    return colors.warn;
  }
  return colors.offline;
}

export function appTone(state: AppState, dark: boolean): string {
  const colors = palette(dark);
  if (state === AppState.Ready) {
    return colors.ok;
  }
  if (state === AppState.Starting || state === AppState.Stopping) {
    return colors.warn;
  }
  return colors.offline;
}

@ComponentV2
export struct Header {
  @Param title: string = '';
  @Param dark: boolean = false;
  @Param pathLabel: string = '';
  @Param pathColor: string = '';
  @Param actionIcon0: Resource | null = null;
  @Param actionIcon: Resource | null = null;
  @Param actionIcon2: Resource | null = null;
  @Param actionIcon3: Resource | null = null;
  @Event onAction0: () => void = () => {
  };
  @Event onAction: () => void = () => {
  };
  @Event onAction2: () => void = () => {
  };
  @Event onAction3: () => void = () => {
  };

  @Builder
  Action(icon: Resource | null, onTap: () => void) {
    if (icon !== null) {
      SymbolGlyph(icon)
        .fontSize(TypeScale.headline)
        .fontColor([palette(this.dark).textSecondary])
        .padding({ left: Metrics.gapS, right: Metrics.gapS })
        .constraintSize({ minWidth: 44, minHeight: 44 })
        .onClick(() => {
          onTap();
        })
    }
  }

  build() {
    Row({ space: Metrics.gapS }) {
      this.Action(this.actionIcon0, (): void => {
        this.onAction0();
      })
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(TypeScale.title)
          .fontWeight(FontWeight.Medium)
          .fontColor(palette(this.dark).textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.pathLabel !== '') {
          Text(this.pathLabel)
            .fontSize(TypeScale.caption)
            .fontColor(this.pathColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      this.Action(this.actionIcon3, (): void => {
        this.onAction3();
      })
      this.Action(this.actionIcon2, (): void => {
        this.onAction2();
      })
      this.Action(this.actionIcon, (): void => {
        this.onAction();
      })
    }
    .width('100%')
    .constraintSize({ minHeight: Metrics.rowSettings })
    .alignItems(VerticalAlign.Center)
    .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin, top: 8, bottom: 8 })
  }
}

@ComponentV2
export struct StateBadge {
  @Param label: string = '';
  @Param color: string = '';
  @Param dark: boolean = false;

  build() {
    Text(this.label)
      .fontSize(TypeScale.caption)
      .fontColor(this.color)
      .padding({ left: Metrics.gapS, right: Metrics.gapS, top: 3, bottom: 3 })
      .backgroundColor(withAlpha(this.color, tileAlpha(this.dark)))
      .borderRadius(Metrics.radiusPill)
      .maxLines(1)
  }
}

@ComponentV2
export struct IconTile {
  @Param icon: string = '';
  @Param accent: string = '#3B6EA5';
  @Param dark: boolean = false;
  @Param small: boolean = false;

  build() {
    Text(this.icon === '' ? '📦' : this.icon)
      .fontSize(this.small ? TypeScale.body : TypeScale.headline)
      .textAlign(TextAlign.Center)
      .width(this.small ? Metrics.iconTileSmall : Metrics.iconTile)
      .height(this.small ? Metrics.iconTileSmall : Metrics.iconTile)
      .backgroundColor(withAlpha(this.accent, tileAlpha(this.dark)))
      .borderRadius(Metrics.radiusIcon)
  }
}

@ComponentV2
export struct EmptyState {
  @Param title: string = '';
  @Param body: string = '';
  @Param actionLabel: string = '';
  @Param dark: boolean = false;
  @Event onAction: () => void = () => {
  };

  build() {
    Column({ space: Metrics.gapM }) {
      Text(this.title)
        .fontSize(TypeScale.headline)
        .fontWeight(FontWeight.Medium)
        .fontColor(palette(this.dark).textPrimary)
        .textAlign(TextAlign.Center)
      Text(this.body)
        .fontSize(TypeScale.body)
        .fontColor(palette(this.dark).textSecondary)
        .textAlign(TextAlign.Center)
        .lineHeight(TypeScale.line(TypeScale.body))
      if (this.actionLabel !== '') {
        Button(this.actionLabel)
          .fontSize(TypeScale.body)
          .fontColor(palette(this.dark).accentOnBg)
          .backgroundColor(palette(this.dark).accent)
          .borderRadius(Metrics.radiusControl)
          .height(Metrics.rowSettings)
          .padding({ left: Metrics.gapL, right: Metrics.gapL })
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .padding(Metrics.gapXL)
    .justifyContent(FlexAlign.Center)
  }
}

@ComponentV2
export struct Notice {
  @Param title: string = '';
  @Param body: string = '';
  @Param actionLabel: string = '';
  @Param actionLabel2: string = '';
  @Param dark: boolean = false;
  @Param tone: string = '';
  @Event onAction: () => void = () => {
  };
  @Event onAction2: () => void = () => {
  };

  @Builder
  Action(label: string, onTap: () => void) {
    if (label !== '') {
      Text(label)
        .fontSize(TypeScale.body)
        .fontColor(palette(this.dark).accent)
        .padding({ top: Metrics.gapS })
        .onClick(() => {
          onTap();
        })
    }
  }

  build() {
    Column({ space: Metrics.gapS }) {
      Text(this.title)
        .fontSize(TypeScale.headline)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.tone === '' ? palette(this.dark).textPrimary : this.tone)
        .textAlign(TextAlign.Center)
      if (this.body !== '') {
        Text(this.body)
          .fontSize(TypeScale.body)
          .fontColor(palette(this.dark).textSecondary)
          .textAlign(TextAlign.Center)
          .lineHeight(TypeScale.line(TypeScale.body))
      }
      Row({ space: Metrics.gapL }) {
        this.Action(this.actionLabel2, (): void => {
          this.onAction2();
        })
        this.Action(this.actionLabel, (): void => {
          this.onAction();
        })
      }
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .padding(Metrics.gapXL)
    .justifyContent(FlexAlign.Center)
  }
}

@ComponentV2
export struct ChoiceRow {
  @Param label: string = '';
  @Param selected: boolean = false;
  @Param dark: boolean = false;
  @Event onSelect: () => void = () => {
  };
  @Param hairline: boolean = false;

  build() {
    Row() {
      Text(this.label)
        .fontSize(TypeScale.body)
        .fontColor(palette(this.dark).textPrimary)
        .layoutWeight(1)
      Text('✓')
        .fontSize(TypeScale.body)
        .fontColor(palette(this.dark).accent)
        .visibility(this.selected ? Visibility.Visible : Visibility.Hidden)
    }
    .width('100%')
    .height(Metrics.rowSettings)
    .alignItems(VerticalAlign.Center)
    .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin })
    .border({ width: { bottom: this.hairline ? Metrics.hairline : 0 }, color: palette(this.dark).hairline })
    .onClick(() => {
      this.onSelect();
    })
  }
}

@ComponentV2
export struct DetailRow {
  @Param label: string = '';
  @Param value: string = '';
  @Param dark: boolean = false;
  @Param mono: boolean = false;
  @Param multiline: boolean = false;

  build() {
    Column({ space: 2 }) {
      Text(this.label)
        .fontSize(TypeScale.caption)
        .fontColor(palette(this.dark).textSecondary)
      Text(this.value)
        .fontSize(this.mono ? TypeScale.footnote : TypeScale.body)
        .fontColor(palette(this.dark).textPrimary)
        .fontFamily(this.mono ? MONO_FAMILY : '')
        .maxLines(this.multiline ? 6 : 1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: Metrics.gapS, bottom: Metrics.gapS })
  }
}

@ComponentV2
export struct SectionHeader {
  @Param label: string = '';
  @Param dark: boolean = false;

  build() {
    Text(this.label)
      .fontSize(TypeScale.caption)
      .fontColor(palette(this.dark).textSecondary)
      .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin, top: Metrics.gapL, bottom: Metrics.gapS })
      .width('100%')
  }
}

@ComponentV2
export struct BusyLine {
  @Param visible: boolean = false;
  @Param dark: boolean = false;

  build() {
    Row() {
      if (this.visible) {
        Progress({ value: 30, total: 100, type: ProgressType.Linear })
          .color(palette(this.dark).accent)
          .width('100%')
          .height(2)
      }
    }
    .width('100%')
    .height(2)
  }
}
