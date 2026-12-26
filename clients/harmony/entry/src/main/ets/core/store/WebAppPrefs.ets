export enum WebOrientation {
  System = 'system',
  Portrait = 'portrait',
  Landscape = 'landscape',
}

export enum WebUserAgent {
  Mobile = 'mobile',
  Desktop = 'desktop',
}

export class WebAppPrefs {
  readonly orientation: WebOrientation;
  readonly userAgent: WebUserAgent;

  constructor(orientation: WebOrientation, userAgent: WebUserAgent) {
    this.orientation = orientation;
    this.userAgent = userAgent;
  }

  static defaults(): WebAppPrefs {
    return new WebAppPrefs(WebOrientation.System, WebUserAgent.Mobile);
  }

  withOrientation(orientation: WebOrientation): WebAppPrefs {
    return new WebAppPrefs(orientation, this.userAgent);
  }

  withUserAgent(userAgent: WebUserAgent): WebAppPrefs {
    return new WebAppPrefs(this.orientation, userAgent);
  }

  static orientationValues(): string[] {
    return [WebOrientation.System, WebOrientation.Portrait, WebOrientation.Landscape];
  }

  static userAgentValues(): string[] {
    return [WebUserAgent.Mobile, WebUserAgent.Desktop];
  }

  encode(): string {
    return `${this.orientation}|${this.userAgent}`;
  }

  static decode(value: string): WebAppPrefs {
    const parts: string[] = value.split('|');
    if (parts.length !== 2) {
      return WebAppPrefs.defaults();
    }
    return new WebAppPrefs(WebAppPrefs.readOrientation(parts[0]), WebAppPrefs.readUserAgent(parts[1]));
  }

  static readOrientation(value: string): WebOrientation {
    if (value === WebOrientation.Portrait) {
      return WebOrientation.Portrait;
    }
    if (value === WebOrientation.Landscape) {
      return WebOrientation.Landscape;
    }
    return WebOrientation.System;
  }

  static readUserAgent(value: string): WebUserAgent {
    return value === WebUserAgent.Desktop ? WebUserAgent.Desktop : WebUserAgent.Mobile;
  }
}
