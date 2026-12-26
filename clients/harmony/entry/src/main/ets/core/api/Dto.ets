import { JsonError, JsonReader, codePoints, hasNoControlCharacters, isBase64, isLaunchFragment, isRfc3339 } from
  '../json/Strict';
import { AppInfo, AppState } from '../model/Models';
import { ClientError, ErrorCode, parseErrorCode } from '../model/Errors';
import { validateAppDto, validateCatalog, validateControl } from './Wire';

const ID_PATTERN = new RegExp('^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');
const NODE_ID_PATTERN = new RegExp('^[a-f0-9]{64}$');
const ACCENT_PATTERN = new RegExp('^#[0-9A-Fa-f]{6}$');
const FINGERPRINT_PATTERN = new RegExp('^[a-f0-9]{64}$');

export class NodeSummaryDto {
  readonly id: string;
  readonly name: string;
  readonly link: string;

  constructor(id: string, name: string, link: string = '') {
    this.id = id;
    this.name = name;
    this.link = link;
  }
}

export type NodeSummary = NodeSummaryDto;

export class AppDto {
  readonly id: string;
  readonly name: string;
  readonly description: string;
  readonly icon: string;
  readonly accent: string;
  readonly launchFragment: string;
  readonly enabled: boolean;
  readonly running: boolean;
  readonly code: string;

  constructor(id: string, name: string, description: string, icon: string, accent: string, launchFragment: string,
    enabled: boolean, running: boolean, code: string) {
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

  toAppInfo(): AppInfo {
    return new AppInfo(this.id, this.name, this.description, this.icon, this.accent, this.launchFragment,
      this.enabled, this.running, this.code as AppState);
  }
}

export class NodesResponse {
  readonly nodes: NodeSummaryDto[];

  constructor(nodes: NodeSummaryDto[]) {
    this.nodes = nodes;
  }
}

export type NodesAnswer = NodesResponse;

export class CatalogResponse {
  readonly ok: boolean;
  readonly computerConnected: boolean;
  readonly code: string;
  readonly apps: AppInfo[];

  constructor(ok: boolean, computerConnected: boolean, code: string, apps: AppInfo[]) {
    this.ok = ok;
    this.computerConnected = computerConnected;
    this.code = code;
    this.apps = apps;
  }
}

export type CatalogAnswer = CatalogResponse;

export enum ControlCode {
  Ready = 'ready',
  Starting = 'starting',
  Stopping = 'stopping',
  Stopped = 'stopped',
  ComputerOffline = 'computer_offline',
  AppNotFound = 'app_not_found',
  StateUpdateFailed = 'state_update_failed'
}

export class ControlResponse {
  readonly ok: boolean;
  readonly action: string;
  readonly computerConnected: boolean;
  readonly enabled: boolean;
  readonly running: boolean;
  readonly code: ControlCode;
  readonly app: AppInfo | null;
  readonly errorCode: string | null;

  constructor(ok: boolean, action: string, computerConnected: boolean, enabled: boolean, running: boolean,
    code: ControlCode, app: AppInfo | null, errorCode: string | null) {
    this.ok = ok;
    this.action = action;
    this.computerConnected = computerConnected;
    this.enabled = enabled;
    this.running = running;
    this.code = code;
    this.app = app;
    this.errorCode = errorCode;
  }

  get state(): AppState {
    return appStateOf(this.enabled, this.running);
  }

  get settled(): boolean {
    return this.code === ControlCode.Ready || this.code === ControlCode.Stopped;
  }
}

export type ControlAnswer = ControlResponse;

export class PairingResponse {
  readonly deviceName: string;
  readonly certificateFingerprint: string;
  readonly credentialPkcs12: string;
  readonly pendingExpiresAt: string;

  constructor(deviceName: string, certificateFingerprint: string, credentialPkcs12: string,
    pendingExpiresAt: string) {
    this.deviceName = deviceName;
    this.certificateFingerprint = certificateFingerprint;
    this.credentialPkcs12 = credentialPkcs12;
    this.pendingExpiresAt = pendingExpiresAt;
  }
}

export type PairingAnswer = PairingResponse;

function appStateOf(enabled: boolean, running: boolean): AppState {
  if (enabled) {
    return running ? AppState.Ready : AppState.Starting;
  }
  return running ? AppState.Stopping : AppState.Stopped;
}

export function decodeAppDto(reader: JsonReader): AppDto {
  reader.rejectUnknown(['id', 'name', 'description', 'icon', 'accent', 'launch_fragment', 'computer_connected',
    'enabled', 'running', 'code']);
  const id: string = reader.pattern('id', ID_PATTERN);
  const name: string = reader.string('name');
  if (name.length === 0 || codePoints(name) > 80 || !hasNoControlCharacters(name)) {
    throw new JsonError(`${reader.context()}.name is out of bounds`);
  }
  const description: string = reader.string('description');
  if (codePoints(description) > 240 || !hasNoControlCharacters(description)) {
    throw new JsonError(`${reader.context()}.description is out of bounds`);
  }
  const icon: string = reader.string('icon');
  if (codePoints(icon) > 4) {
    throw new JsonError(`${reader.context()}.icon is out of bounds`);
  }
  if (!hasNoControlCharacters(icon)) {
    throw new JsonError(`${reader.context()}.icon carries control characters`);
  }
  const accent: string = reader.pattern('accent', ACCENT_PATTERN);
  const launchFragment: string = reader.string('launch_fragment');
  if (!isLaunchFragment(launchFragment)) {
    throw new JsonError(`${reader.context()}.launch_fragment is not a fragment`);
  }
  if (!reader.bool('computer_connected')) {
    throw new JsonError(`${reader.context()}.computer_connected is false for an application`);
  }
  const enabled: boolean = reader.bool('enabled');
  const running: boolean = reader.bool('running');
  const code: string = reader.enumValue('code', ['ready', 'starting', 'stopping', 'stopped']);
  validateAppDto(id, code, enabled, running);
  return new AppDto(id, name, description, icon, accent, launchFragment, enabled, running, code);
}

function decodeApp(reader: JsonReader): AppInfo {
  return decodeAppDto(reader).toAppInfo();
}

function readCode(text: string, what: string): JsonReader {
  try {
    return JsonReader.parse(text, what);
  } catch (error) {
    throw ClientError.client(`${what} is not the JSON this client reads`);
  }
}

export function decodeNodes(text: string): NodesAnswer {
  const reader: JsonReader = readCode(text, 'the nodes answer');
  try {
    reader.rejectUnknown(['ok', 'nodes']);
    if (!reader.bool('ok')) {
      throw new JsonError('the nodes answer is not ok');
    }
    const nodes: NodeSummary[] = [];
    for (const entry of reader.array('nodes')) {
      const node: JsonReader = JsonReader.of(entry, 'the nodes answer');
      node.rejectUnknown(['id', 'name', 'link']);
      const name: string = node.string('name');
      if (name.length === 0) {
        throw new JsonError('the nodes answer names a node with an empty name');
      }
      const link: string = node.optionalString('link') ?? '';
      if (link !== '' && link !== 'local' && link !== 'tunnel') {
        throw new JsonError('the nodes answer declares a link that is neither local nor tunnel');
      }
      nodes.push(new NodeSummaryDto(node.pattern('id', NODE_ID_PATTERN), name, link));
    }
    return new NodesResponse(nodes);
  } catch (error) {
    throw ClientError.client(`the nodes answer is not one this client reads: ${(error as Error).message}`);
  }
}

export function decodeCatalog(text: string): CatalogAnswer {
  const reader: JsonReader = readCode(text, 'the catalog answer');
  try {
    reader.rejectUnknown(['ok', 'computer_connected', 'code', 'apps']);
    if (!reader.bool('ok')) {
      throw new JsonError('the catalog answer is not ok');
    }
    const connected: boolean = reader.bool('computer_connected');
    const code: string = reader.enumValue('code', ['ready', 'computer_offline']);
    const apps: AppInfo[] = [];
    for (const entry of reader.array('apps')) {
      const app: AppInfo = decodeApp(JsonReader.of(entry, 'the catalog answer'));
      apps.push(app);
    }
    const answer: CatalogAnswer = new CatalogResponse(true, connected, code, apps);
    validateCatalog(connected, code, apps);
    return answer;
  } catch (error) {
    throw ClientError.client(`the catalog answer is not one this client reads: ${(error as Error).message}`);
  }
}

export function decodeControl(text: string): ControlAnswer {
  const reader: JsonReader = readCode(text, 'the control answer');
  try {
    reader.rejectUnknown(['ok', 'action', 'computer_connected', 'enabled', 'running', 'code', 'app', 'error_code']);
    const ok: boolean = reader.bool('ok');
    const action: string = reader.enumValue('action', ['status', 'start', 'stop']);
    const connected: boolean = reader.bool('computer_connected');
    const enabled: boolean = reader.bool('enabled');
    const running: boolean = reader.bool('running');
    const code: string = reader.enumValue('code',
      ['ready', 'starting', 'stopping', 'stopped', 'computer_offline', 'app_not_found', 'state_update_failed']);
    const appReader: JsonReader | null = reader.optionalObject('app');
    const app: AppInfo | null = appReader === null ? null : decodeApp(appReader);
    const errorCode: string | null = reader.optionalString('error_code');
    validateControl(code, enabled, running, errorCode);
    return new ControlResponse(ok, action, connected, enabled, running, code as ControlCode, app, errorCode);
  } catch (error) {
    throw ClientError.client(`the control answer is not one this client reads: ${(error as Error).message}`);
  }
}

export function decodePairing(text: string): PairingAnswer {
  const reader: JsonReader = readCode(text, 'the pairing answer');
  try {
    reader.rejectUnknown(['ok', 'device_name', 'certificate_fingerprint', 'credential_format', 'credential_pkcs12',
      'pending_expires_at']);
    if (!reader.bool('ok')) {
      throw new JsonError('the pairing answer is not ok');
    }
    const deviceName: string = reader.string('device_name');
    if (deviceName.length === 0 || !hasNoControlCharacters(deviceName)) {
      throw new JsonError('the pairing answer names a device this client cannot show');
    }
    const fingerprint: string = reader.pattern('certificate_fingerprint', FINGERPRINT_PATTERN);
    const format: string = reader.string('credential_format');
    if (format !== 'pkcs12') {
      throw new JsonError('the pairing answer offers a credential this client cannot read');
    }
    const pkcs12: string = reader.string('credential_pkcs12');
    if (!isBase64(pkcs12)) {
      throw new JsonError('the pairing answer offers a credential that is not base64');
    }
    const expires: string = reader.string('pending_expires_at');
    if (!isRfc3339(expires)) {
      throw new JsonError('the pairing answer carries an expiry that is not an instant');
    }
    return new PairingResponse(deviceName, fingerprint, pkcs12, expires);
  } catch (error) {
    throw ClientError.client(`the pairing answer is not one this client reads: ${(error as Error).message}`);
  }
}

export function failureCode(text: string): ErrorCode | null {
  let reader: JsonReader;
  try {
    reader = JsonReader.parse(text, 'the refusal');
  } catch (error) {
    return null;
  }
  try {
    reader.rejectUnknown(['ok', 'code']);
    const ok: boolean = reader.bool('ok');
    const code: string = reader.string('code');
    if (ok) {
      return null;
    }
    return parseErrorCode(code);
  } catch (error) {
    return null;
  }
}

export function decodeError(text: string): ErrorCode {
  const reader: JsonReader = readCode(text, 'the refusal');
  reader.rejectUnknown(['ok', 'code']);
  if (reader.bool('ok')) {
    throw new JsonError('a refusal says it is ok');
  }
  const parsed: ErrorCode | null = parseErrorCode(reader.string('code'));
  if (parsed === null) {
    throw new JsonError('the refusal names a code this client does not know');
  }
  return parsed;
}
