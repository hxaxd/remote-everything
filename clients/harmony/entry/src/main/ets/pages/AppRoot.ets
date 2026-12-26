import { deviceInfo } from '@kit.BasicServicesKit';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { model } from '../app/AppModel';
import { Strings, defaultDeviceName } from '../app/i18n/Strings';
import { Metrics } from '../app/theme/Tokens';
import { palette } from '../app/ui/Components';
import { HomeScreen } from '../app/ui/HomeScreen';
import { PairScreen } from '../app/ui/PairScreen';
import { NodeScreen } from '../app/ui/NodeScreen';
import { SettingsScreen } from '../app/ui/SettingsScreen';
import { WebScreen } from '../app/web/WebScreen';

@Entry
@ComponentV2
struct AppRoot {
  @Local private stack: NavPathStack = new NavPathStack();

  build() {
    Stack() {
      Navigation(this.stack) {
        Column() {
          HomeScreen()
        }
        .width('100%')
        .height('100%')
      }
      .mode(model.wide ? NavigationMode.Split : NavigationMode.Stack)
      .hideNavBar(model.paneFullscreen)
      .navBarWidth('38%')
      .navBarWidthRange(['320vp', '480vp'])
      .hideTitleBar(true)
      .navDestination(this.destination)
      .customNavContentTransition((from: NavContentInfo, to: NavContentInfo,
        operation: NavigationOperation) => {
        return {
          timeout: 320,
          transition: (proxy: NavigationTransitionProxy): void => {
            if (operation === NavigationOperation.POP) {
              proxy.finishTransition();
              return;
            }
            setTimeout((): void => {
              proxy.finishTransition();
            }, 180);
          }
        };
      })
      .width('100%')
      .height('100%')
      .backgroundColor(palette(model.dark).bg)

      if (model.toast !== '' || model.toastText !== '') {
        Column() {
          Text(model.toastText !== '' ? model.toastText : Strings.text(model.toast))
            .fontSize(Metrics.rowSettings > 0 ? 13 : 13)
            .fontColor(palette(model.dark).textPrimary)
            .padding({ left: Metrics.gapM, right: Metrics.gapM, top: Metrics.gapS, bottom: Metrics.gapS })
            .backgroundColor(palette(model.dark).bgElevated)
            .borderRadius(Metrics.radiusControl)
            .border({ width: Metrics.hairline, color: palette(model.dark).hairline })
            .maxLines(2)
        }
        .width('100%')
        .height('100%')
        .padding({ left: Metrics.gapM, right: Metrics.gapM, bottom: Metrics.gapXL })
        .justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(palette(model.dark).bg)
  }

  @Builder
  destination(name: string) {
    if (name === 'add') {
      PairScreen()
    } else if (name === 'node') {
      NodeScreen()
    } else if (name === 'web') {
      WebScreen()
    } else if (name === 'settings') {
      SettingsScreen()
    }
  }

  aboutToAppear(): void {
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    model.attachStack(this.stack);
    model.setDeviceName(defaultDeviceName());
    const link: string = model.pendingLink;
    if (link !== '') {
      model.openFromLink(model.consumePendingLink());
    }
    model.listenWindowSize(this.getUIContext().getHostContext());
    model.foregroundChanged(true);
    model.startNodesRefresh();
  }

  onPageShow(): void {
    model.foregroundChanged(true);
  }

  onPageHide(): void {
    model.foregroundChanged(false);
  }

  onBackPress(): boolean {
    return model.onSystemBack();
  }
}
