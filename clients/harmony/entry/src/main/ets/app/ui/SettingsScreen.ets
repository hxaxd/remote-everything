import { Appearance, Identity, Language } from '../../core/model/Models';
import { pasteboard } from '@kit.BasicServicesKit';
import { MessageKeys } from '../../core/model/MessageKeys';
import { LinkTrouble, linkKindKey } from '../../core/diag/LinkReport';
import { UpdateVerdict } from '../../core/update/UpdateChecker';
import { model } from '../AppModel';
import { Strings } from '../i18n/Strings';
import { Metrics, TypeScale } from '../theme/Tokens';
import { ChoiceRow, DetailRow, Header, SectionHeader, SCREEN_FADE, palette } from './Components';

@ComponentV2
export struct SettingsScreen {
  build() {
    NavDestination() {
      Column() {
        Header({
          title: Strings.text(MessageKeys.SETTINGS_TITLE),
          dark: model.dark,
          actionIcon0: $r('sys.symbol.chevron_left'),
          onAction0: () => {
            model.goBack();
          }
        })
        Scroll() {
          Column() {
            SectionHeader({ label: Strings.text(MessageKeys.SETTINGS_LANGUAGE), dark: model.dark })
            ChoiceRow({
              label: Strings.text(MessageKeys.SETTINGS_LANGUAGE_SYSTEM),
              selected: model.settings.language === Language.System,
              dark: model.dark,
              onSelect: () => {
                model.setLanguage(Language.System);
              }
            })
            ChoiceRow({
              label: Strings.text(MessageKeys.LANGUAGE_ZH),
              selected: model.settings.language === Language.Chinese,
              dark: model.dark,
              hairline: true,
              onSelect: () => {
                model.setLanguage(Language.Chinese);
              }
            })
            ChoiceRow({
              label: Strings.text(MessageKeys.LANGUAGE_EN),
              selected: model.settings.language === Language.English,
              dark: model.dark,
              onSelect: () => {
                model.setLanguage(Language.English);
              }
            })
            SectionHeader({ label: Strings.text(MessageKeys.SETTINGS_APPEARANCE), dark: model.dark })
            ChoiceRow({
              label: Strings.text(MessageKeys.SETTINGS_APPEARANCE_SYSTEM),
              selected: model.settings.appearance === Appearance.System,
              dark: model.dark,
              onSelect: () => {
                model.setAppearance(Appearance.System);
              }
            })
            ChoiceRow({
              label: Strings.text(MessageKeys.SETTINGS_APPEARANCE_LIGHT),
              selected: model.settings.appearance === Appearance.Light,
              dark: model.dark,
              hairline: true,
              onSelect: () => {
                model.setAppearance(Appearance.Light);
              }
            })
            ChoiceRow({
              label: Strings.text(MessageKeys.SETTINGS_APPEARANCE_DARK),
              selected: model.settings.appearance === Appearance.Dark,
              dark: model.dark,
              onSelect: () => {
                model.setAppearance(Appearance.Dark);
              }
            })
            SectionHeader({ label: Strings.text(MessageKeys.SETTINGS_IDENTITIES), dark: model.dark })
            if (model.identities.length === 0) {
              DetailRow({ label: Strings.text(MessageKeys.SETTINGS_NO_IDENTITIES), value: '', dark: model.dark })
                .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin })
            }
            ForEach(model.identities, (identity: Identity) => {
              this.IdentityCard(identity)
            }, (identity: Identity) =>
              // The card builder receives the connection issue by value. Rebuild when it appears or clears.
              `${identity.origin}|${model.troubleFor(identity.origin) !== null ? 1 : 0}|${model.fontScale > 1.3 ? 1 : 0}`)
            SectionHeader({ label: Strings.text(MessageKeys.SETTINGS_ABOUT), dark: model.dark })
            this.VersionRowView()
            this.AboutRowView(
              Strings.text(MessageKeys.SETTINGS_PROTOCOL_VERSION),
              `${model.protocolVersion()}`,
              null
            )
            this.AboutRowView(
              Strings.text(MessageKeys.SETTINGS_DEVICE_NAME),
              model.deviceName,
              () => {
                this.copy(model.deviceName);
              }
            )
            Blank().height(Metrics.gapXL)
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .transition(SCREEN_FADE)
      .height('100%')
      .backgroundColor(palette(model.dark).bg)
    }
    .hideTitleBar(true)
    .backgroundColor(palette(model.dark).bg)
  }

  @Builder
  IdentityCard(identity: Identity) {
    Column() {
      Column() {
        if (model.fontScale > 1.3) {
          Column({ space: Metrics.gapS }) {
            Column({ space: 2 }) { this.IdentityDetails(identity) }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            this.ForgetControl(identity)
          }.width('100%')
        } else {
          Row({ space: Metrics.gapS }) {
            Column({ space: 2 }) { this.IdentityDetails(identity) }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            this.ForgetControl(identity)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        if (model.troubleFor(identity.origin) !== null) {
          Row({ space: Metrics.gapS }) {
            Text(this.troubleReason(identity))
              .fontSize(TypeScale.caption)
              .fontColor(palette(model.dark).danger)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(Strings.text(MessageKeys.SETTINGS_COPY_ERROR))
              .fontSize(TypeScale.caption)
              .fontColor(palette(model.dark).accentOnBg)
              .maxLines(1)
              .padding({ left: Metrics.gapS, right: Metrics.gapS, top: 2, bottom: 2 })
              .onClick(() => {
                this.copyReport(identity);
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ top: 2, right: Metrics.gapS })
        }
      }
      .width('100%')
      .padding({ left: Metrics.gapM, right: Metrics.gapS, top: Metrics.gapS, bottom: Metrics.gapS })
      .backgroundColor(palette(model.dark).bgElevated)
      .borderRadius(Metrics.radiusCard)
      .border({ width: 1, color: palette(model.dark).hairline })
    }
    .width('100%')
    .padding({ left: Metrics.gapM, right: Metrics.gapM, top: Metrics.gapS, bottom: Metrics.gapS })
  }

  @Builder
  IdentityDetails(identity: Identity) {
    Text(identity.origin)
      .fontSize(TypeScale.body)
      .fontColor(palette(model.dark).textPrimary)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick(() => {
        this.copy(identity.origin);
      })
    Text(identity.deviceName)
      .fontSize(TypeScale.body)
      .fontColor(palette(model.dark).textSecondary)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick(() => {
        this.copy(identity.deviceName);
      })
  }

  @Builder
  ForgetControl(identity: Identity) {
    Text(Strings.text(MessageKeys.SETTINGS_FORGET))
      .fontSize(TypeScale.body)
      .fontColor(palette(model.dark).danger)
      .maxLines(model.fontScale > 1.3 ? 2 : 1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .padding({ left: Metrics.gapS, right: Metrics.gapS, top: Metrics.gapS, bottom: Metrics.gapS })
      .onClick(() => {
        this.confirmForget(identity);
      })
  }

  private troubleReason(identity: Identity): string {
    const trouble: LinkTrouble | null = model.troubleFor(identity.origin);
    return trouble === null ? '' : Strings.text(linkKindKey(trouble.kind));
  }

  private copyReport(identity: Identity): void {
    const report: string = model.troubleReport(identity);
    if (report.length === 0) {
      return;
    }
    this.copy(report);
  }

  private copy(value: string): void {
    if (value.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      pasteboard.getSystemPasteboard().setDataSync(data);
      model.showBriefToast(MessageKeys.ACTION_COPIED);
    } catch (error) {
    }
  }

  @Builder
  VersionRowView() {
    Column() {
      Row({ space: Metrics.gapM }) {
        Text(Strings.text(MessageKeys.SETTINGS_VERSION))
          .fontSize(TypeScale.body)
          .fontColor(palette(model.dark).textPrimary)
        Text(this.versionValueText())
          .fontSize(TypeScale.caption)
          .fontColor(this.versionValueColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.End)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.versionDetailText() !== '') {
        Text(this.versionDetailText())
          .fontSize(TypeScale.caption)
          .fontColor(this.versionDetailColor())
          .width('100%')
          .padding({ top: 4 })
      }
    }
    .width('100%')
    .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin, top: Metrics.gapS, bottom: Metrics.gapS })
    .onClick(() => {
      model.checkUpdate();
    })
  }

  private versionValueText(): string {
    const currentVersion: string = `${model.version()} (${model.build()})`;
    if (model.checkingUpdate) {
      return `${Strings.text(MessageKeys.SETTINGS_UPDATES_CHECKING)} · ${currentVersion}`;
    }
    if (model.update === null) {
      return currentVersion;
    }
    if (model.update.verdict === UpdateVerdict.UpToDate) {
      return `${Strings.text(MessageKeys.SETTINGS_UPDATES_NONE)} · ${currentVersion}`;
    }
    if (model.update.verdict === UpdateVerdict.Available) {
      return Strings.text2(
        MessageKeys.SETTINGS_UPDATES_AVAILABLE,
        model.update.versionName,
        `${model.update.buildNumber}`
      );
    }
    return currentVersion;
  }

  private versionValueColor(): string {
    if (!model.checkingUpdate && model.update !== null) {
      if (model.update.verdict === UpdateVerdict.Available) {
        return palette(model.dark).accent;
      }
      if (model.update.verdict === UpdateVerdict.ProtocolChanged) {
        return palette(model.dark).danger;
      }
    }
    return palette(model.dark).textSecondary;
  }

  private versionDetailText(): string {
    if (model.checkingUpdate || model.update === null) {
      return '';
    }
    if (model.update.verdict === UpdateVerdict.Available) {
      return Strings.text(MessageKeys.SETTINGS_UPDATES_STORE_HINT);
    }
    if (model.update.verdict === UpdateVerdict.ProtocolChanged) {
      return `${Strings.text(MessageKeys.SETTINGS_UPDATES_PROTOCOL)} ${Strings.text(MessageKeys.SETTINGS_UPDATES_STORE_HINT)}`;
    }
    if (model.update.verdict === UpdateVerdict.Unreachable) {
      return Strings.text(MessageKeys.SETTINGS_UPDATES_FAILED);
    }
    return '';
  }

  private versionDetailColor(): string {
    if (model.update !== null) {
      if (model.update.verdict === UpdateVerdict.ProtocolChanged ||
          model.update.verdict === UpdateVerdict.Unreachable) {
        return palette(model.dark).danger;
      }
    }
    return palette(model.dark).textSecondary;
  }

  @Builder
  AboutRowView(label: string, value: string, onValue: (() => void) | null) {
    Row({ space: Metrics.gapM }) {
      Text(label)
        .fontSize(TypeScale.body)
        .fontColor(palette(model.dark).textPrimary)
      Text(value)
        .fontSize(TypeScale.caption)
        .fontColor(palette(model.dark).textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: Metrics.pageMargin, right: Metrics.pageMargin, top: Metrics.gapS, bottom: Metrics.gapS })
    .onClick(() => {
      if (onValue !== null && value.length > 0) {
        onValue();
      }
    })
  }

  private confirmForget(identity: Identity): void {
    const options: AlertDialogParamWithButtons = {
      title: identity.origin,
      message: `${Strings.text(MessageKeys.SETTINGS_FORGET)}\n` +
        Strings.text(MessageKeys.SETTINGS_FORGET_CONFIRM),
      primaryButton: {
        value: Strings.text(MessageKeys.ACTION_CANCEL),
        fontColor: palette(model.dark).textSecondary,
        action: () => {
        }
      },
      secondaryButton: {
        value: Strings.text(MessageKeys.SETTINGS_FORGET),
        fontColor: palette(model.dark).danger,
        action: () => {
          model.removeIdentity(identity.origin);
        }
      }
    };
    try {
      this.getUIContext().showAlertDialog(options);
    } catch (error) {
    }
  }
}
