import { ServerPin } from '../model/Models';
import { Cadence } from '../model/Cadence';
import { CredentialMaterial, IdentityVault } from '../identity/IdentityVault';
import { ClientError, ErrorCode, FailureSide } from '../model/Errors';
import { CatalogAnswer, ControlAnswer, decodeCatalog, decodeControl, decodeNodes, decodePairing, failureCode,
  NodesAnswer, PairingAnswer } from './Dto';
import { validateActivation } from './Wire';
import { ApiReply, ApiRequest, SessionIdentity, Transport } from './Transport';

const PAIR_PATH = '/__remote_everything_pair';
const ACTIVATE_PATH = '/__remote_everything_activate';
const NODES_PATH = '/__remote_everything/nodes';

// A stop can include the application’s shutdown command, so it has a longer request budget.
const STOP_READ_TIMEOUT_MS: number = 30000;

export class Activation {
  readonly catalog: CatalogAnswer | null;
  readonly pending: boolean;
  readonly failure: ClientError | null;

  private constructor(catalog: CatalogAnswer | null, pending: boolean, failure: ClientError | null) {
    this.catalog = catalog;
    this.pending = pending;
    this.failure = failure;
  }

  static admitted(catalog: CatalogAnswer): Activation {
    return new Activation(catalog, false, null);
  }

  static waiting(): Activation {
    return new Activation(null, true, null);
  }

  static refused(error: ClientError): Activation {
    return new Activation(null, false, error);
  }
}

export class ProtocolClient {
  private readonly transport: Transport = new Transport();
  private readonly vault: IdentityVault;
  private readonly pins: Map<string, string> = new Map<string, string>();
  private readonly epochs: Map<string, number> = new Map<string, number>();
  private readonly versions: Map<string, number> = new Map<string, number>();
  private readonly credentialKeys: Map<string, string> = new Map<string, string>();
  private generation: number = 0;

  constructor(vault: IdentityVault) {
    this.vault = vault;
  }

  async connect(origin: string, serverPin: ServerPin | null, credentialKey: string = origin): Promise<void> {
    const pinKey: string = serverPin === null ? '' : `${serverPin.certFingerprint}|${serverPin.publicKeyPin}`;
    const version: number = this.vault.version(credentialKey);
    const generation: number = this.generation;
    if (this.transport.has(origin) && this.pins.get(origin) === pinKey && this.versions.get(origin) === version && this.credentialKeys.get(origin) === credentialKey) {
      return;
    }
    const epoch: number = this.epochs.get(origin) ?? 0;
    const material: CredentialMaterial = await this.vault.material(credentialKey);
    try {
      if ((this.epochs.get(origin) ?? 0) !== epoch || this.vault.version(credentialKey) !== version || this.generation !== generation) {
        throw ClientError.transport('identity changed while opening the session');
      }
      // Another caller may have opened this same session while the credential was loading.
      if (this.transport.has(origin) && this.pins.get(origin) === pinKey && this.versions.get(origin) === version && this.credentialKeys.get(origin) === credentialKey) {
        return;
      }
      const identity: SessionIdentity = new SessionIdentity(copyOf(material.archive), material.password, serverPin);
      this.transport.close(origin);
      this.transport.open(origin, identity);
      this.pins.set(origin, pinKey);
      this.versions.set(origin,version);
      this.credentialKeys.set(origin,credentialKey);
    } finally {
      material.wipe();
    }
  }

  release(origin: string): void {
    this.epochs.set(origin, (this.epochs.get(origin) ?? 0) + 1);
    this.pins.delete(origin);
    this.versions.delete(origin);
    this.credentialKeys.delete(origin);
    this.transport.close(origin);
  }

  releaseAll(): void {
    this.generation += 1;
    this.pins.clear();
    this.versions.clear();
    this.credentialKeys.clear();
    this.transport.closeAll();
  }

  async pair(origin: string, invitation: string, deviceName: string, credentialPassword: string,
    serverPin: ServerPin | null): Promise<PairingAnswer> {
    const body: string = JSON.stringify({
      device_name: deviceName,
      credential_password: credentialPassword
    });
    const request: ApiRequest = new ApiRequest('POST', PAIR_PATH, null, body, Cadence.requestTimeoutMs);
    const reply: ApiReply = await this.transport.sendAnonymous(origin, serverPin, request,
      { 'authorization': `Invitation ${invitation}` });
    return this.answer(reply, 'the pairing answer', (text: string) => decodePairing(text));
  }

  async activate(origin: string, nodeId: string): Promise<Activation> {
    const reply: ApiReply = await this.transport.send(origin,
      new ApiRequest('POST', ACTIVATE_PATH, nodeId, null, Cadence.requestTimeoutMs));
    if (reply.status === 202) {
      if (failureCode(reply.body) !== ErrorCode.ApprovalPending) {
        throw ClientError.client('invalid pending activation answer');
      }
      return Activation.waiting();
    }
    const catalog: CatalogAnswer =
      this.answer(reply, 'the activation answer', (text: string) => decodeCatalog(text));
    try {
      validateActivation(catalog.computerConnected, catalog.code);
    } catch (error) {
      throw ClientError.client('the activation answer is not a connected catalog');
    }
    return Activation.admitted(catalog);
  }

  async nodes(origin: string, timeoutMs: number = Cadence.probeTimeoutMs): Promise<NodesAnswer> {
    const reply: ApiReply = await this.transport.send(origin, new ApiRequest('GET', NODES_PATH, null, null, timeoutMs));
    return this.answer(reply, 'the nodes answer', (text: string) => decodeNodes(text));
  }

  async apps(origin: string, nodeId: string): Promise<CatalogAnswer> {
    const reply: ApiReply = await this.transport.send(origin,
      new ApiRequest('GET', `/__remote_everything/apps`, nodeId, null, Cadence.requestTimeoutMs));
    return this.answer(reply, 'the catalog answer', (text: string) => decodeCatalog(text));
  }

  async status(origin: string, nodeId: string, appId: string, timeoutMs: number = Cadence.requestTimeoutMs): Promise<ControlAnswer> {
    return this.control(origin, nodeId, appId, 'status', timeoutMs);
  }

  async start(origin: string, nodeId: string, appId: string): Promise<ControlAnswer> {
    return this.control(origin, nodeId, appId, 'start');
  }

  async stop(origin: string, nodeId: string, appId: string): Promise<ControlAnswer> {
    return this.control(origin, nodeId, appId, 'stop');
  }

  async open(origin: string, nodeId: string, appId: string): Promise<string> {
    const reply: ApiReply = await this.transport.send(origin,
      new ApiRequest('GET', `/__remote_everything/open/${appId}`, nodeId, null, Cadence.requestTimeoutMs));
    if (reply.status < 300 || reply.status > 399) {
      const code: ErrorCode | null = failureCode(reply.body);
      throw this.failure(reply, code);
    }
    const location: string | null = reply.location;
    if (location === null || location === '') {
      throw ClientError.client('the gateway answered no location for an application');
    }
    const absolute: string = this.resolve(origin, location);
    if (!belongsToGateway(origin, absolute)) {
      throw ClientError.client('the gateway pointed at an origin that is not its own');
    }
    return absolute;
  }

  private async control(origin: string, nodeId: string, appId: string, action: string, timeoutMs: number = Cadence.requestTimeoutMs): Promise<ControlAnswer> {
    const method: string = action === 'status' ? 'GET' : 'POST';
    const timeout: number = action === 'stop' ? STOP_READ_TIMEOUT_MS : timeoutMs;
    const reply: ApiReply = await this.transport.send(origin,
      new ApiRequest(method, `/__remote_everything/apps/${appId}/${action}`, nodeId, null, timeout));
    return this.answer(reply, 'the control answer', (text: string) => decodeControl(text));
  }

  async fetchRelease(url: string, timeoutMs: number): Promise<string> {
    return await this.transport.fetchDocument(url, timeoutMs);
  }

  private resolve(origin: string, location: string): string {
    if (location.startsWith('https://')) {
      return location;
    }
    if (location.startsWith('/')) {
      return `${origin}${location}`;
    }
    return `${origin}/${location}`;
  }

  private answer<T>(reply: ApiReply, what: string, decode: (text: string) => T): T {
    if (reply.ok) {
      try {
        return decode(reply.body);
      } catch (error) {
        if (error instanceof ClientError) {
          throw error;
        }
        throw ClientError.client(`${what} could not be read`);
      }
    }
    throw this.failure(reply, failureCode(reply.body));
  }

  private failure(reply: ApiReply, code: ErrorCode | null): ClientError {
    const retryAfter: number = reply.retryAfterSeconds > 0 ? reply.retryAfterSeconds * 1000 : 0;
    const side: FailureSide = code === null && reply.status > 0 ? FailureSide.Client : FailureSide.Wire;
    return new ClientError(code, reply.status, 'the gateway refused the request', retryAfter, side);
  }
}

function copyOf(data: Uint8Array): ArrayBuffer {
  const copy: Uint8Array = new Uint8Array(data.length);
  copy.set(data);
  return copy.buffer as ArrayBuffer;
}

export function belongsToGateway(origin: string, url: string): boolean {
  if (!url.startsWith('https://') || url.substring(8).split('/')[0].includes('@')) { return false; }
  const gatewayHost: string = hostOf(origin).toLowerCase();
  const targetHost: string = hostOf(url).toLowerCase();
  if (gatewayHost === '' || targetHost === '') {
    return false;
  }
  if (targetHost === gatewayHost) {
    return true;
  }
  if (gatewayHost.includes(':') || /^[0-9.]+$/.test(gatewayHost)) {
    return false;
  }
  return targetHost.endsWith(`.${gatewayHost}`);
}

export function hostOf(url: string): string {
  const scheme: number = url.indexOf('://');
  if (scheme < 0) {
    return '';
  }
  let authority: string = url.substring(scheme + 3);
  const stop: number = firstIndexOf(authority, ['/', '?', '#']);
  if (stop >= 0) {
    authority = authority.substring(0, stop);
  }
  if (authority.includes('@')) {
    authority = authority.substring(authority.indexOf('@') + 1);
  }
  if (authority.startsWith('[')) {
    const close: number = authority.indexOf(']');
    return close < 0 ? '' : authority.substring(0, close + 1);
  }
  const colon: number = authority.lastIndexOf(':');
  return colon < 0 ? authority : authority.substring(0, colon);
}

function firstIndexOf(text: string, needles: string[]): number {
  let found: number = -1;
  for (const needle of needles) {
    const at: number = text.indexOf(needle);
    if (at >= 0 && (found < 0 || at < found)) {
      found = at;
    }
  }
  return found;
}
