import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { model } from './AppModel';
import { BuildInfo } from './BuildInfo';
import { WebDownloads } from './web/WebDownloads';
import { HuksVault } from '../core/identity/HuksVault';

const DOMAIN: number = 0x0000;
const TAG: string = 'RemoteEverything';

export default class EntryAbility extends UIAbility {
  private openedLink: string = '';

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
    this.handleWant(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.handleWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      webview.WebviewController.initializeWebEngine();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'the web engine was already initialised');
    }
    WebDownloads.install(this.context);
    new HuksVault().selfTest().catch(() => {});
    model.setVersions(BuildInfo.versionName(), BuildInfo.buildNumber());
    model.boot(this.context).then(() => {
      windowStage.loadContent('pages/AppRoot').catch((error: Error) => {
        hilog.error(DOMAIN, TAG, `loadContent failed: ${error.message}`);
      });
    }).catch((error: Error) => {
      hilog.error(DOMAIN, TAG, `boot failed: ${error.message}`);
      windowStage.loadContent('pages/AppRoot').catch(() => {
      });
    });
  }

  onForeground(): void {
    model.foregroundChanged(true);
  }

  onBackground(): void {
    model.foregroundChanged(false);
  }

  onConfigurationUpdate(configuration: Configuration): void {
    model.fontScale = configuration.fontSizeScale ?? model.fontScale;
    model.refreshSystemDark(configuration.colorMode);
  }

  private handleWant(want: Want): void {
    const uri: string | undefined = want.uri;
    if (uri === undefined || uri === '') {
      return;
    }
    if (!uri.toLowerCase().startsWith('remote-everything://')) {
      return;
    }
    if (uri === this.openedLink) {
      // Ability recreation can deliver the same invitation again after a language change.
      return;
    }
    this.openedLink = uri;
    model.openFromLink(uri);
  }
}
