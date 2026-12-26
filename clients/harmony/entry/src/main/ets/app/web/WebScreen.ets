import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { ServerPin } from '../../core/model/Models';
import { MessageKeys } from '../../core/model/MessageKeys';
import { chainMatchesPin, PinVerdict } from '../../core/api/Pinning';
import { ClientAuthPolicy } from '../../core/api/ClientAuthPolicy';
import { hostOf } from '../../core/api/Origins';
import { WebAppPrefs, WebOrientation, WebUserAgent } from '../../core/store/WebAppPrefs';
import { model } from '../AppModel';
import { Strings } from '../i18n/Strings';
import { Metrics, TypeScale } from '../theme/Tokens';
import { Notice, SCREEN_FADE, palette } from '../ui/Components';
import { WindowLayout } from '../WindowLayout';
import { WebPanel } from './WebPanel';
import { WebSessions } from './WebSessions';
import { WebDownloads } from './WebDownloads';
import { WebPermissions } from './WebPermissions';
import { showWebFileChooser } from './WebFileChooser';
const MAX_RENDER_REBUILDS = 2;

@ComponentV2
export struct WebScreen {
  @Local private url: string = '';
  @Local private loadFailed: boolean = false;
  @Local private pagePainted: boolean = false;
  @Local private prefs: WebAppPrefs = WebAppPrefs.defaults();
  @Local private panelShown: boolean = false;
  @Local private controller: webview.WebviewController = new webview.WebviewController();
  @Local private popupShown: boolean = false;
  @Local private popupPainted: boolean = false;
  @Local private popupController: webview.WebviewController = new webview.WebviewController();
  private prepared: boolean = false;
  private disposed: boolean = false;
  private closing: boolean = false;
  private scope: string = '';
  private sessionUrl: string = '';
  private preparation: Promise<void> = Promise.resolve();
  private releaseTask: Promise<void> | null = null;
  private rendererDead: boolean = false;
  private defaultUserAgent: string = '';
  private renderCrashes: number = 0;
  private videoFullscreen: FullScreenExitHandler | null = null;
  private permissionEpoch: number = 0;

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Bottom }) {
        Column() {
          if (this.url === '' && (model.webFailed !== '' || this.loadFailed)) {
            Notice({
              title: Strings.text(MessageKeys.WEB_LOAD_FAILED),
              body: model.webFailed === '' ? '' : Strings.text(model.webFailed),
              actionLabel: Strings.text(MessageKeys.ACTION_RETRY),
              actionLabel2: Strings.text(MessageKeys.ACTION_BACK),
              dark: model.dark,
              onAction: () => {
                this.retry();
              },
              onAction2: () => {
                this.exit();
              }
            })
          } else if (this.url === '') {
            this.LoadingSurface()
          } else {
            // The Web component reads its initial URL once. Later navigations use the controller.
            Web({ src: this.url, controller: this.controller, incognitoMode: true })
              .multiWindowAccess(true)
              .onWindowNew((event: OnWindowNewEvent) => {
                this.closePopup();
                this.popupController = new webview.WebviewController();
                event.handler.setWebController(this.popupController);
                this.popupPainted = false;
                this.popupShown = true;
              })
              .layoutWeight(1)
              .width('100%')
              .javaScriptAccess(true)
              .domStorageAccess(true)
              .fileAccess(false)
              .mediaPlayGestureAccess(false)
              .onControllerAttached(() => {
                try {
                  WebDownloads.bind(this.controller);
                } catch (error) {
                  model.showToast(MessageKeys.WEB_DOWNLOAD_FAILED);
                }
                // Set the user agent before the first request leaves this controller.
                this.applyUserAgent(this.prefs.userAgent, false);
              })
              .onClientAuthenticationRequest((event: OnClientAuthenticationEvent) => {
                this.presentCertificate(event);
              })
              .onSslErrorEvent((event: SslErrorEvent) => {
                this.decideAboutCertificate(event);
              })
              .onShowFileSelector((event: OnShowFileSelectorEvent) => showWebFileChooser(event, model.abilityContext()))
              .onPermissionRequest((event: OnPermissionRequestEvent) => {
                WebPermissions.requestMedia(event, model.abilityContext(), this.permissionFor(event.request.getOrigin()));
              })
              .onGeolocationShow((event: OnGeolocationShowEvent) => {
                WebPermissions.requestLocation(event, model.abilityContext(), this.permissionFor(event.origin));
              })
              .onFullScreenEnter((event: FullScreenEnterEvent) => {
                this.panelShown = false;
                this.videoFullscreen = event.handler;
              })
              .onFullScreenExit(() => {
                this.videoFullscreen = null;
              })
              .onLoadIntercept((event: OnLoadInterceptEvent) => {
                return this.interceptLoad(event);
              })
              .onPageEnd(() => {
                this.loadFailed = false;
              })
              .onPageBegin(() => { this.permissionEpoch += 1; })
              .onFirstContentfulPaint(() => {
                if (!this.closing && !this.disposed) { this.pagePainted = true; }
              })
              .onErrorReceive((event: OnErrorReceiveEvent) => {
                if (!this.closing && event.request.isMainFrame()) {
                  this.loadFailed = true;
                }
              })
              .onRenderExited(() => {
                this.rendererDead = true;
                if (this.closing || this.disposed) { return; }
                this.renderCrashes += 1;
                if (this.renderCrashes > MAX_RENDER_REBUILDS) {
                  this.loadFailed = true;
                } else {
                  this.retry(false);
                }
              })
              .darkMode(WebDarkMode.Auto)
              .forceDarkAccess(false)
              .backgroundColor('#FFFFFF')
          }
        }
        .width('100%')
        .height('100%')
        .transition(SCREEN_FADE)
        .backgroundColor(palette(model.dark).bg)

        if (this.url !== '' && !this.pagePainted && model.webFailed === '' && !this.loadFailed) {
          this.LoadingSurface()
        }

        if (this.url !== '' && (model.webFailed !== '' || this.loadFailed)) {
          Notice({
            title: Strings.text(MessageKeys.WEB_LOAD_FAILED),
            body: model.webFailed === '' ? '' : Strings.text(model.webFailed),
            actionLabel: Strings.text(MessageKeys.ACTION_RETRY),
            actionLabel2: Strings.text(MessageKeys.ACTION_BACK),
            dark: model.dark,
            onAction: () => {
              this.retry();
            },
            onAction2: () => {
              this.exit();
            }
          })
          .width('100%')
          .height('100%')
          .backgroundColor(palette(model.dark).bg)
        }

        if (this.popupShown) {
          Stack({ alignContent: Alignment.TopEnd }) {
            Web({ src: 'about:blank', controller: this.popupController, incognitoMode: true })
              .backgroundColor('#FFFFFF')
              .width('100%').height('100%')
              .javaScriptAccess(true).domStorageAccess(true).fileAccess(false)
              .mediaPlayGestureAccess(false).multiWindowAccess(false)
              .onControllerAttached(() => {
                WebDownloads.bind(this.popupController);
                this.popupController.setCustomUserAgent(this.controller.getUserAgent());
              })
              .onPageBegin(() => { this.permissionEpoch += 1; })
              .onFirstContentfulPaint(() => {
                if (!this.closing && !this.disposed) { this.popupPainted = true; }
              })
              .onErrorReceive((event: OnErrorReceiveEvent) => {
                if (event.request.isMainFrame()) { this.closePopup(); }
              })
              .onClientAuthenticationRequest((event: OnClientAuthenticationEvent) => { this.presentCertificate(event); })
              .onSslErrorEvent((event: SslErrorEvent) => { this.decideAboutCertificate(event); })
              .onShowFileSelector((event: OnShowFileSelectorEvent) => showWebFileChooser(event, model.abilityContext()))
              .onPermissionRequest((event: OnPermissionRequestEvent) => {
                WebPermissions.requestMedia(event, model.abilityContext(), this.permissionFor(event.request.getOrigin()));
              })
              .onGeolocationShow((event: OnGeolocationShowEvent) => {
                WebPermissions.requestLocation(event, model.abilityContext(), this.permissionFor(event.origin));
              })
              .onLoadIntercept((event: OnLoadInterceptEvent) => {
                const url: string = event.data.getRequestUrl();
                if (url.startsWith('https://') || url.startsWith('about:')) { return false; }
                return this.interceptLoad(event);
              })
              .onFullScreenEnter((event: FullScreenEnterEvent) => { this.videoFullscreen = event.handler; })
              .onFullScreenExit(() => { this.videoFullscreen = null; })
              .onWindowExit(() => { this.closePopup(); })
              .onRenderExited(() => { this.closePopup(); })
            if (!this.popupPainted) {
              this.LoadingSurface()
            }
            Button(Strings.text(MessageKeys.ACTION_BACK))
              .margin(Metrics.gapM).onClick(() => { this.closePopup(); })
          }.width('100%').height('100%')
        }

        if (this.panelShown) {
          WebPanel({
            prefs: this.prefs,
            dark: model.dark,
            onOrientation: (orientation: WebOrientation) => {
              this.chooseOrientation(orientation);
            },
            onUserAgent: (userAgent: WebUserAgent) => {
              this.chooseUserAgent(userAgent);
            },
            onRefresh: () => {
              this.panelShown = false;
              this.reload();
            },
            onExit: () => {
              this.exit();
            },
            onDismiss: () => {
              this.panelShown = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(palette(model.dark).bg)
    .onBackPressed(() => {
      return this.handleBack();
    })
    .onShown(() => {
      if (model.web === null && model.webFailed === '' && model.selectedApp !== null) {
        this.prepared = false;
      }
      this.startPreparation();
    })
    .onWillDisappear(() => {
      this.leaveScreen();
    })
  }

  @Builder
  LoadingSurface() {
    Column({ space: Metrics.gapM }) {
      LoadingProgress().width(36).height(36).color(palette(model.dark).accent)
      Text(Strings.text(MessageKeys.WEB_LOADING))
        .fontSize(TypeScale.body)
        .fontColor(palette(model.dark).textSecondary)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(palette(model.dark).bg)
  }

  private startPreparation(): void {
    if (this.prepared || this.closing || this.disposed) { return; }
    this.preparation = this.prepare();
  }

  private async prepare(): Promise<void> {
    if (this.prepared || this.disposed) {
      return;
    }
    this.prepared = true;
    const app = model.selectedApp;
    if (app === null) {
      model.closeWeb();
      return;
    }
    this.prefs = model.webAppPrefs(this.appKey(app.id));
    WindowLayout.applyFullscreen(this.hostContext(), true);
    WindowLayout.applyOrientation(this.hostContext(), this.prefs.orientation);
    await model.beginWeb(model.catalogNodeId, app);
    model.openAppSettled();
    const session = model.web;
    if (session === null) {
      return;
    }
    if (this.disposed) { return; }
    try {
      this.sessionUrl = session.url;
      this.scope = await WebSessions.enter(session.gatewayOrigin, `${session.nodeId}/${session.appId}`, session.url);
      if (!this.disposed) {
        this.rendererDead = false;
        this.pagePainted = false;
        this.url = session.url;
      }
    } catch (error) {
      model.failWeb(MessageKeys.WEB_SESSION_FAILED);
      this.loadFailed = true;
    }
  }

  private async retry(manual: boolean = true): Promise<void> {
    if (this.closing || this.disposed || model.selectedApp === null) { return; }
    if (manual) { this.renderCrashes = 0; }
    try {
      await this.release();
      this.releaseTask = null;
      this.closing = false;
      this.controller = new webview.WebviewController();
      this.defaultUserAgent = '';
      this.prepared = false;
      this.loadFailed = false;
      this.startPreparation();
    } catch (error) {
      model.failWeb(MessageKeys.WEB_SESSION_FAILED);
    }
  }

  private async exit(): Promise<void> {
    if (this.disposed) { return; }
    this.disposed = true;
    try {
      await this.release();
    } catch (error) {
      model.showToast(MessageKeys.WEB_SESSION_FAILED);
    }
    model.leaveWeb();
  }

  private release(): Promise<void> {
    if (this.releaseTask !== null) { return this.releaseTask; }
    this.closing = true;
    this.closePopup();
    this.panelShown = false;
    this.releaseTask = this.finishSession();
    return this.releaseTask;
  }

  private async finishSession(): Promise<void> {
    await this.preparation;
    if (this.scope === '') { return; }
    await WebSessions.leave(this.scope, this.sessionUrl,
      () => this.destroyPage(), () => this.destroyPage());
    this.scope = '';
  }

  private async destroyPage(): Promise<void> {
    const detached: Promise<void>[] = [this.waitForDetach(this.controller), this.waitForDetach(this.popupController)];
    this.url = '';
    this.popupShown = false;
    await Promise.all(detached);
  }

  private async waitForDetach(controller: webview.WebviewController): Promise<void> {
    if (controller.getAttachState() !== webview.ControllerAttachState.ATTACHED) { return; }
    await new Promise<void>((resolve, reject) => {
      const changed = (state: webview.ControllerAttachState): void => {
        if (state !== webview.ControllerAttachState.UNATTACHED) { return; }
        clearTimeout(timeout);
        controller.off('controllerAttachStateChange', changed);
        resolve();
      };
      const timeout: number = setTimeout(() => {
        controller.off('controllerAttachStateChange', changed);
        reject(new Error('browser context teardown timed out'));
      }, 3000);
      controller.on('controllerAttachStateChange', changed);
    });
  }

  private reload(): void {
    this.retry();
  }

  private closePopup(): void {
    this.permissionEpoch += 1;
    if (this.popupShown) {
      try { this.popupController.stop(); } catch (error) {}
      this.popupShown = false;
    }
  }

  private handleBack(): boolean {
    if (this.closing) { return true; }
    if (this.popupShown) { this.closePopup(); return true; }
    const fullscreen: FullScreenExitHandler | null = this.videoFullscreen;
    if (fullscreen !== null) {
      this.videoFullscreen = null;
      try {
        fullscreen.exitFullScreen();
      } catch (error) {
      }
      return true;
    }
    if (this.panelShown) {
      this.panelShown = false;
      return true;
    }
    this.panelShown = true;
    return true;
  }

  private leaveScreen(): void {
    this.disposed = true;
    this.release().catch(() => { model.showToast(MessageKeys.WEB_SESSION_FAILED); });
    this.panelShown = false;
    this.videoFullscreen = null;
    WindowLayout.applyFullscreen(this.hostContext(), false);
    WindowLayout.applyOrientation(this.hostContext(), WebOrientation.System);
    model.closeWeb();
  }

  private chooseOrientation(orientation: WebOrientation): void {
    this.prefs = this.prefs.withOrientation(orientation);
    model.saveWebAppPrefs(this.currentAppKey(), this.prefs);
    WindowLayout.applyOrientation(this.hostContext(), orientation);
  }

  private chooseUserAgent(userAgent: WebUserAgent): void {
    this.prefs = this.prefs.withUserAgent(userAgent);
    model.saveWebAppPrefs(this.currentAppKey(), this.prefs);
    this.applyUserAgent(userAgent, true);
  }

  private applyUserAgent(userAgent: WebUserAgent, reload: boolean): void {
    try {
      if (this.defaultUserAgent === '') {
        this.defaultUserAgent = this.controller.getUserAgent();
      }
      const agent: string = userAgent === WebUserAgent.Desktop
        ? WebScreen.desktopUserAgent(this.defaultUserAgent)
        : this.defaultUserAgent;
      this.controller.setCustomUserAgent(agent);
      if (reload) {
        // A refresh would reuse the previous user agent.
        this.loadCurrentPage();
      }
    } catch (error) {
    }
  }

  private loadCurrentPage(): void {
    try {
      const current: string = this.controller.getUrl();
      if (current === '') {
        this.reload();
        return;
      }
      this.controller.loadUrl(current);
    } catch (error) {
      this.reload();
    }
  }

  private static desktopUserAgent(mobile: string): string {
    const webkit: string = WebScreen.match(mobile, 'AppleWebKit/[0-9.]+', 'AppleWebKit/537.36');
    const chrome: string = WebScreen.match(mobile, 'Chrome/[0-9.]+', '');
    if (chrome === '') {
      return mobile.replace('Mobile ', '');
    }
    return `Mozilla/5.0 (X11; Linux x86_64) ${webkit} (KHTML, like Gecko) ${chrome} Safari/537.36`;
  }

  private static match(value: string, pattern: string, fallback: string): string {
    const found: string[] = value.match(new RegExp(pattern)) ?? [];
    return found.length > 0 ? found[0] : fallback;
  }

  private appKey(appId: string): string {
    return `${model.catalogNodeId}/${appId}`;
  }

  private currentAppKey(): string {
    const app = model.selectedApp;
    return this.appKey(app === null ? '' : app.id);
  }

  private hostContext(): Context | undefined {
    try {
      return this.getUIContext().getHostContext();
    } catch (error) {
      return undefined;
    }
  }

  private permissionFor(origin: string): () => boolean {
    // A system prompt can outlive the page that requested access.
    const epoch: number = this.permissionEpoch;
    return (): boolean => epoch === this.permissionEpoch && !this.closing && !this.disposed &&
      origin.startsWith('https://') && this.isKnownApplicationHost(hostOf(origin));
  }
  private interceptLoad(event: OnLoadInterceptEvent): boolean {
    if (!event.data.isMainFrame()) {
      return false;
    }
    if (this.closing || this.disposed) { return true; }
    const url: string = event.data.getRequestUrl();
    if (url.startsWith('about:') || url.startsWith('data:') || url.startsWith('blob:')) {
      return false;
    }
    if (!url.startsWith('https://')) {
      this.openExternally(url);
      return true;
    }
    if (this.isKnownApplicationHost(hostOf(url))) {
      return false;
    }
    this.openExternally(url);
    return true;
  }

  private async openExternally(url: string): Promise<void> {
    const context: common.UIAbilityContext | null = model.abilityContext();
    if (context === null) {
      return;
    }
    try {
      await context.startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      });
    } catch (error) {
    }
  }

  private presentCertificate(event: OnClientAuthenticationEvent): void {
    const session = model.web;
    if (session === null) {
      // Canceling a stale challenge can suppress later certificate requests.
      return;
    }
    if (!this.isKnownApplicationHost(event.host) ||
      !ClientAuthPolicy.portMatches(event.port, session.gatewayOrigin, session.url)) {
      return;
    }
    try {
      event.handler.confirm(session.keyUri, CredentialType.CREDENTIAL_APP);
    } catch (error) {
    }
  }

  private isKnownApplicationHost(host: string): boolean {
    const session = model.web;
    if (session === null) {
      return false;
    }
    if (ClientAuthPolicy.isKnownApplicationHost(session.gatewayOrigin, session.url, host)) {
      return true;
    }
    return model.isKnownApplicationHost(session.gatewayOrigin, host);
  }

  private decideAboutCertificate(event: SslErrorEvent): void {
    const session = model.web;
    const pin: ServerPin | null = session === null ? null : session.serverPin;
    if (pin === null) {
      this.refuse(event);
      return;
    }
    const chain: Uint8Array[] = event.certChainData === undefined ? [] : event.certChainData;
    const host: string = hostOf(event.url);
    if (host === '' || !this.isKnownApplicationHost(host) ||
      chain.length === 0 || chainMatchesPin(chain, pin, host) === PinVerdict.Refused) {
      this.refuse(event);
      return;
    }
    try {
      event.handler.handleConfirm();
    } catch (error) {
    }
  }

  private refuse(event: SslErrorEvent): void {
    try {
      event.handler.handleCancel();
    } catch (error) {
    }
    model.failWeb(MessageKeys.PAIR_NETWORK);
    this.loadFailed = true;
  }
}
