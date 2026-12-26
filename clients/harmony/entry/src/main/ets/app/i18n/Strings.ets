import { i18n } from '@kit.LocalizationKit';
import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { AppState, Appearance, Language } from '../../core/model/Models';
import { MessageKeys } from '../../core/model/MessageKeys';

export class Strings {
  private static manager: resourceManager.ResourceManager | null = null;
  private static language: Language = Language.System;

  static attach(manager: resourceManager.ResourceManager, language: Language): void {
    Strings.manager = manager;
    Strings.language = language;
  }

  static apply(context: common.UIAbilityContext, language: Language): void {
    Strings.language = language;
    try {
      if (language === Language.System) {
        i18n.System.setAppPreferredLanguage('default');
        const system: string = i18n.System.getSystemLanguage();
        context.getApplicationContext().setLanguage(system.startsWith('zh') ? 'zh-Hans' : system);
      } else {
        const tag: string = language === Language.Chinese ? 'zh-Hans' : 'en';
        i18n.System.setAppPreferredLanguage(tag);
        context.getApplicationContext().setLanguage(tag);
      }
    } catch (error) {
    }
  }

  static text(key: string): string {
    return Strings.byName(MessageKeys.resource(key));
  }

  static text1(key: string, first: string): string {
    return Strings.byName1(MessageKeys.resource(key), first);
  }

  static text2(key: string, first: string, second: string): string {
    return Strings.byName2(MessageKeys.resource(key), first, second);
  }

  static byName(name: string): string {
    const manager: resourceManager.ResourceManager | null = Strings.manager;
    if (manager === null) {
      return name;
    }
    try {
      return manager.getStringByNameSync(name);
    } catch (error) {
      return name;
    }
  }

  private static byName1(name: string, first: string): string {
    const manager: resourceManager.ResourceManager | null = Strings.manager;
    if (manager === null) {
      return name;
    }
    try {
      return manager.getStringByNameSync(name, first);
    } catch (error) {
      return name;
    }
  }

  private static byName2(name: string, first: string, second: string): string {
    const manager: resourceManager.ResourceManager | null = Strings.manager;
    if (manager === null) {
      return name;
    }
    try {
      return manager.getStringByNameSync(name, first, second);
    } catch (error) {
      return name;
    }
  }

  static appState(state: AppState): string {
    return Strings.text(MessageKeys.forAppState(state));
  }
}

export function defaultDeviceName(): string {
  try {
    const market: string = deviceInfo.marketName;
    if (market.length > 0) {
      return market;
    }
  } catch (error) {
  }
  try {
    const product: string = deviceInfo.productModel;
    if (product.length > 0) {
      return product;
    }
  } catch (error) {
  }
  return Strings.byName(deviceCategoryResource());
}

export function deviceCategoryResource(): string {
  let type: string = '';
  try {
    type = deviceInfo.deviceType;
  } catch (error) {
    type = '';
  }
  if (type === 'phone') {
    return 'device_category_phone';
  }
  if (type === 'tablet') {
    return 'device_category_tablet';
  }
  return 'device_category_default';
}
