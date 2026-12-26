import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { MessageKeys } from '../../core/model/MessageKeys';
import { Strings } from '../i18n/Strings';
import { model } from '../AppModel';

export class WebDownloads {
  private static delegate: webview.WebDownloadDelegate | null = null;
  private static context: common.UIAbilityContext | null = null;
  private static installed: boolean = false;
  private static targets: Map<string, string> = new Map();
  private static items: Map<string, webview.WebDownloadItem> = new Map();
  private static accepting: boolean = false;
  private static generation: number = 0;
  private static sessionDelegate: webview.WebDownloadDelegate | null = null;

  static allowSession(): void {
    WebDownloads.generation += 1;
    WebDownloads.accepting = true;
  }

  static stopSession(): void {
    WebDownloads.accepting = false;
    WebDownloads.generation += 1;
    for (const item of WebDownloads.items.values()) {
      item.cancel();
    }
    WebDownloads.items.clear();
    WebDownloads.targets.clear();
  }

  static install(context: common.UIAbilityContext): void {
    WebDownloads.context = context;
    if (WebDownloads.installed) {
      return;
    }
    WebDownloads.installed = true;
    const delegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();
    delegate.onBeforeDownload((item: webview.WebDownloadItem) => {
      item.cancel();
    });
    try {
      webview.WebDownloadManager.setDownloadDelegate(delegate);
      WebDownloads.delegate = delegate;
    } catch (error) {
      WebDownloads.installed = false;
    }
  }

  /** Each controller captures its lease, so late callbacks cannot join the next application. */
  static bind(controller: webview.WebviewController): void {
    const generation: number = WebDownloads.generation;
    const delegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();
    delegate.onBeforeDownload((item: webview.WebDownloadItem) => {
      if (!WebDownloads.accepting || generation !== WebDownloads.generation) {
        item.cancel();
        return;
      }
      WebDownloads.begin(item);
    });
    delegate.onDownloadFinish((item: webview.WebDownloadItem) => {
      if (generation === WebDownloads.generation) { WebDownloads.finish(item); }
    });
    delegate.onDownloadFailed((item: webview.WebDownloadItem) => {
      if (generation !== WebDownloads.generation) { return; }
      WebDownloads.items.delete(item.getGuid());
      WebDownloads.targets.delete(item.getGuid());
      if (WebDownloads.accepting) { model.showToast(MessageKeys.WEB_DOWNLOAD_FAILED); }
    });
    controller.setDownloadDelegate(delegate);
    WebDownloads.sessionDelegate = delegate;
  }

  private static begin(item: webview.WebDownloadItem): void {
    const context: common.UIAbilityContext | null = WebDownloads.context;
    if (context === null || !WebDownloads.accepting) {
      item.cancel();
      return;
    }
    try {
      const directory: string = `${context.filesDir}/downloads`;
      if (!fs.accessSync(directory)) {
        fs.mkdirSync(directory, true);
      }
      const path: string = `${directory}/${WebDownloads.sanitise(item.getSuggestedFileName())}`;
      WebDownloads.targets.set(item.getGuid(), path);
      WebDownloads.items.set(item.getGuid(), item);
      item.start(path);
    } catch (error) {
      item.cancel();
      model.showToast(MessageKeys.WEB_DOWNLOAD_FAILED);
    }
  }

  private static finish(item: webview.WebDownloadItem): void {
    WebDownloads.items.delete(item.getGuid());
    const path: string | undefined = WebDownloads.targets.get(item.getGuid());
    const name: string = WebDownloads.sanitise(item.getSuggestedFileName());
    WebDownloads.targets.delete(item.getGuid());
    if (path === undefined) {
      return;
    }
    model.showToastText(Strings.text1(MessageKeys.WEB_DOWNLOAD_SAVED,
      `${Strings.text(MessageKeys.WEB_DOWNLOADS)}/${name}`));
    WebDownloads.offer(path, name);
  }

  private static offer(path: string, name: string): void {
    const context: common.UIAbilityContext | null = WebDownloads.context;
    if (context === null) {
      return;
    }
    const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    options.newFileNames = [name];
    const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    documentPicker.save(options).then((uris: string[]) => {
      if (uris.length === 0) {
        return;
      }
      WebDownloads.copy(path, uris[0]);
    }).catch((error: Object) => {
    });
  }

  private static copy(from: string, to: string): void {
    let source: fs.File | null = null;
    let target: fs.File | null = null;
    try {
      source = fs.openSync(from, fs.OpenMode.READ_ONLY);
      target = fs.openSync(to, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.copyFileSync(source.fd, target.fd);
    } catch (error) {
      model.showToast(MessageKeys.WEB_DOWNLOAD_FAILED);
    } finally {
      WebDownloads.closeQuietly(source);
      WebDownloads.closeQuietly(target);
    }
  }

  private static closeQuietly(file: fs.File | null): void {
    if (file === null) {
      return;
    }
    try {
      fs.closeSync(file);
    } catch (error) {
    }
  }

  private static sanitise(name: string): string {
    let cleaned: string = '';
    for (let index: number = 0; index < name.length; index += 1) {
      const character: string = name.charAt(index);
      cleaned += (character === '/' || character === '\\' || character === ':' || character === '*'
        || character === '?' || character === '"' || character === '<' || character === '>'
        || character === '|') ? '_' : character;
    }
    cleaned = cleaned.trim();
    if (cleaned === '') {
      return 'download';
    }
    return cleaned.length > 120 ? cleaned.substring(cleaned.length - 120) : cleaned;
  }
}
