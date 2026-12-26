import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import { Appearance } from '../core/model/Models';
import { WebOrientation } from '../core/store/WebAppPrefs';

export const WIDE_WIDTH_VP = 840;

export class WindowLayout {
  static applySystemBars(context: common.UIAbilityContext, dark: boolean): void {
    window.getLastWindow(context).then((host: window.Window) => {
      return host.setWindowSystemBarProperties({
        statusBarContentColor: dark ? '#FFFFFF' : '#000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
      });
    }).catch(() => {});
  }
  static listenWindowSize(context: Context | undefined, onWideChange: (wide: boolean, shortSideVp: number) => void): void {
    if (context === undefined) {
      return;
    }
    const report = (widthPx: number, heightPx: number, density: number): void => {
      if (density <= 0) {
        return;
      }
      onWideChange(widthPx / density >= WIDE_WIDTH_VP,
        Math.min(widthPx, heightPx) / density);
    };
    try {
      const screen: display.Display = display.getDefaultDisplaySync();
      report(screen.width, screen.height, screen.densityPixels);
    } catch (error) {
    }
    const measure = (size: window.Size): void => {
      try {
        const density: number = display.getDefaultDisplaySync().densityPixels;
        report(size.width, size.height, density);
      } catch (error) {
      }
    };
    let pending: Promise<window.Window>;
    try {
      pending = window.getLastWindow(context);
    } catch (error) {
      return;
    }
    pending.then((host: window.Window) => {
      try {
        host.on('windowSizeChange', measure);
      } catch (error) {
      }
    }).catch(() => {
    });
  }

  static readSystemDark(context: common.UIAbilityContext): boolean {
    try {
      return context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (error) {
      return false;
    }
  }

  static effectiveDark(appearance: Appearance, systemDark: boolean): boolean {
    if (appearance === Appearance.Dark) {
      return true;
    }
    if (appearance === Appearance.Light) {
      return false;
    }
    return systemDark;
  }

  static applyFullscreen(context: Context | undefined, enabled: boolean): void {
    if (context === undefined) {
      return;
    }
    window.getLastWindow(context).then((host: window.Window) => {
      try {
        host.setWindowLayoutFullScreen(enabled);
      } catch (error) {
      }
      try {
        host.setWindowSystemBarEnable(enabled ? [] : ['status', 'navigation']);
      } catch (error) {
      }
    }).catch(() => {
    });
  }

  static applyOrientation(context: Context | undefined, orientation: WebOrientation): void {
    if (context === undefined) {
      return;
    }
    const wanted: window.Orientation = orientation === WebOrientation.Portrait
      ? window.Orientation.PORTRAIT
      : orientation === WebOrientation.Landscape
        ? window.Orientation.LANDSCAPE
        : window.Orientation.UNSPECIFIED;
    window.getLastWindow(context).then((host: window.Window) => {
      try {
        host.setPreferredOrientation(wanted);
      } catch (error) {
        // Freeform and split-screen windows may ignore the requested orientation.
      }
    }).catch(() => {
    });
  }

  static applyColorMode(context: common.UIAbilityContext, appearance: Appearance): void {
    try {
      const mode: ConfigurationConstant.ColorMode = appearance === Appearance.Dark
        ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : appearance === Appearance.Light
          ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
          : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      context.getApplicationContext().setColorMode(mode);
    } catch (error) {
    }
  }
}
