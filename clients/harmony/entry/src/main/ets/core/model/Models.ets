export enum AppState {
  Ready = 'ready',
  Starting = 'starting',
  Stopping = 'stopping',
  Stopped = 'stopped'
}

export enum NodeStatus {
  Unknown = 'unknown',
  OnlineLan = 'onlineLan',
  OnlineTunnel = 'onlineTunnel',
  Offline = 'offline',
  PendingApproval = 'pendingApproval'
}

export enum Appearance {
  System = 'system',
  Light = 'light',
  Dark = 'dark'
}

export enum Language {
  System = 'system',
  Chinese = 'zh',
  English = 'en'
}

export class ServerPin {
  readonly certFingerprint: string;
  readonly publicKeyPin: string;

  constructor(certFingerprint: string, publicKeyPin: string) {
    this.certFingerprint = certFingerprint;
    this.publicKeyPin = publicKeyPin;
  }
}

export class Identity {
  readonly origin: string;
  readonly deviceName: string;
  readonly certFingerprint: string;
  readonly credentialRef: string;
  readonly serverPin: ServerPin | null;
  readonly createdAt: number;

  constructor(origin: string, deviceName: string, certFingerprint: string, credentialRef: string,
    serverPin: ServerPin | null, createdAt: number) {
    this.origin = origin;
    this.deviceName = deviceName;
    this.certFingerprint = certFingerprint;
    this.credentialRef = credentialRef;
    this.serverPin = serverPin;
    this.createdAt = createdAt;
  }

  withCredential(credentialRef: string, certFingerprint: string): Identity {
    return new Identity(this.origin, this.deviceName, certFingerprint, credentialRef, this.serverPin,
      this.createdAt);
  }
}

export function sameIdentity(left: Identity, right: Identity): boolean {
  return left.origin === right.origin && left.certFingerprint === right.certFingerprint &&
    left.credentialRef === right.credentialRef && left.createdAt === right.createdAt &&
    left.serverPin?.publicKeyPin === right.serverPin?.publicKeyPin &&
    left.serverPin?.certFingerprint === right.serverPin?.certFingerprint;
}

export enum LinkKind {
  Local = 'local',
  Tunnel = 'tunnel'
}

export class GatewayPath {
  readonly origin: string;
  readonly identityRef: string;
  readonly reachable: boolean | null;
  readonly latencyMs: number | null;
  readonly isPrivate: boolean;
  readonly lastCheckedAt: number | null;
  // A local gateway can use a tunnel to reach the node. Prefer its declared link type.
  readonly link: LinkKind;

  constructor(origin: string, identityRef: string, reachable: boolean | null, latencyMs: number | null,
    isPrivate: boolean, lastCheckedAt: number | null, link: LinkKind | null = null) {
    this.origin = origin;
    this.identityRef = identityRef;
    this.reachable = reachable;
    this.latencyMs = latencyMs;
    this.isPrivate = isPrivate;
    this.lastCheckedAt = lastCheckedAt;
    this.link = link === null ? (isPrivate ? LinkKind.Local : LinkKind.Tunnel) : link;
  }

  withProbe(reachable: boolean, latencyMs: number, at: number): GatewayPath {
    return new GatewayPath(this.origin, this.identityRef, reachable, latencyMs, this.isPrivate, at, this.link);
  }
}

export class Node {
  readonly id: string;
  readonly name: string;
  readonly paths: GatewayPath[];

  constructor(id: string, name: string, paths: GatewayPath[]) {
    this.id = id;
    this.name = name;
    this.paths = paths;
  }
}

export class AppInfo {
  readonly id: string;
  readonly name: string;
  readonly description: string;
  readonly icon: string;
  readonly accent: string;
  readonly launchFragment: string;
  readonly enabled: boolean;
  readonly running: boolean;
  readonly code: AppState;

  constructor(id: string, name: string, description: string, icon: string, accent: string, launchFragment: string,
    enabled: boolean, running: boolean, code: AppState) {
    this.id = id;
    this.name = name;
    this.description = description;
    this.icon = icon;
    this.accent = accent;
    this.launchFragment = launchFragment;
    this.enabled = enabled;
    this.running = running;
    this.code = code;
  }
}

export class CachedNodes {
  readonly origin: string;
  readonly nodes: Node[];
  readonly fetchedAt: number;

  constructor(origin: string, nodes: Node[], fetchedAt: number) {
    this.origin = origin;
    this.nodes = nodes;
    this.fetchedAt = fetchedAt;
  }
}
