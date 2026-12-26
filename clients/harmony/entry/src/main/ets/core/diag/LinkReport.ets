import { ClientError, FailureSide, NetworkError, WireProtocolError } from '../model/Errors';
import { MessageKeys } from '../model/MessageKeys';

export enum TroubleKind {
  NoNetwork = 'no_network',
  Unreachable = 'unreachable',
  Refused = 'refused',
  BadAnswer = 'bad_answer',
  Unknown = 'unknown'
}

export class LinkTrouble {
  readonly kind: TroubleKind;
  readonly at: number;
  readonly since: number;
  readonly attempts: number;
  readonly code: string | null;
  readonly httpStatus: number | null;
  readonly detail: string | null;
  readonly lastGoodAt: number | null;

  constructor(kind: TroubleKind, at: number, since: number, attempts: number, code: string | null = null,
              httpStatus: number | null = null, detail: string | null = null,
              lastGoodAt: number | null = null) {
    this.kind = kind;
    this.at = at;
    this.since = since;
    this.attempts = attempts;
    this.code = code;
    this.httpStatus = httpStatus;
    this.detail = detail;
    this.lastGoodAt = lastGoodAt;
  }
}

export class LinkAttempt {
  readonly at: number;
  readonly kind: TroubleKind;

  constructor(at: number, kind: TroubleKind) {
    this.at = at;
    this.kind = kind;
  }
}

export class LinkFailure {
  readonly kind: TroubleKind;
  readonly code: string | null;
  readonly httpStatus: number | null;
  readonly detail: string | null;

  constructor(kind: TroubleKind, code: string | null = null, httpStatus: number | null = null,
              detail: string | null = null) {
    this.kind = kind;
    this.code = code;
    this.httpStatus = httpStatus;
    this.detail = detail;
  }
}

export class LinkReportInput {
  readonly appName: string;
  readonly client: string;
  readonly protocol: string;
  readonly system: string;
  readonly origin: string;
  readonly deviceName: string;
  readonly network: string;
  readonly machines: string[];
  readonly trouble: LinkTrouble;
  readonly attempts: LinkAttempt[];
  readonly time: (at: number) => string;

  constructor(appName: string, client: string, protocol: string, system: string, origin: string,
              deviceName: string, network: string, machines: string[], trouble: LinkTrouble,
              attempts: LinkAttempt[], time: (at: number) => string) {
    this.appName = appName;
    this.client = client;
    this.protocol = protocol;
    this.system = system;
    this.origin = origin;
    this.deviceName = deviceName;
    this.network = network;
    this.machines = machines;
    this.trouble = trouble;
    this.attempts = attempts;
    this.time = time;
  }
}

export const LINK_ATTEMPTS_KEPT: number = 4;

const DETAIL_CHARS: number = 200;

export function classifyFailure(failure: ClientError | NetworkError | WireProtocolError | Error,
                               offline: boolean): LinkFailure {
  if (offline) {
    return new LinkFailure(TroubleKind.NoNetwork, null, null, describe(failure));
  }
  if (failure instanceof ClientError) {
    if (failure.code !== null) {
      return new LinkFailure(TroubleKind.Refused, failure.code, failure.httpStatus, describe(failure));
    }
    if (failure.side === FailureSide.Client) {
      return new LinkFailure(TroubleKind.BadAnswer, null, null, describe(failure));
    }
    return new LinkFailure(TroubleKind.Unreachable, null, null, describe(failure));
  }
  if (failure instanceof WireProtocolError) {
    return new LinkFailure(TroubleKind.BadAnswer, null, null, describe(failure));
  }
  if (failure instanceof NetworkError) {
    return new LinkFailure(TroubleKind.Unreachable, null, null, describe(failure));
  }
  return new LinkFailure(TroubleKind.Unknown, null, null, describe(failure));
}

export function describe(failure: ClientError | NetworkError | WireProtocolError | Error): string {
  let name: string = 'Error';
  let message: string = '';
  try {
    const given: string = failure.name !== undefined ? `${failure.name}` : '';
    name = given.length > 0 ? given : 'Error';
    message = failure.message !== undefined ? `${failure.message}`.trim() : '';
  } catch (error) {
    return 'unknown failure';
  }
  if (message.length === 0) {
    return name;
  }
  const detail: string = message.length > DETAIL_CHARS ? `${message.substring(0, DETAIL_CHARS)}…` : message;
  return `${name}: ${detail}`;
}

export function linkKindKey(kind: TroubleKind): string {
  if (kind === TroubleKind.NoNetwork) {
    return MessageKeys.DIAG_CAUSE_NO_NETWORK;
  }
  if (kind === TroubleKind.Unreachable) {
    return MessageKeys.DIAG_CAUSE_UNREACHABLE;
  }
  if (kind === TroubleKind.Refused) {
    return MessageKeys.DIAG_CAUSE_REFUSED;
  }
  if (kind === TroubleKind.BadAnswer) {
    return MessageKeys.DIAG_CAUSE_BAD_ANSWER;
  }
  return MessageKeys.DIAG_CAUSE_UNKNOWN;
}

export function buildLinkReport(input: LinkReportInput, say: (key: string, arg: string | null) => string): string {
  const trouble: LinkTrouble = input.trouble;
  const title: string = say(MessageKeys.DIAG_TITLE, null);
  const lines: string[] = [];

  lines.push(`${input.appName} · ${title}`);
  lines.push(`${say(MessageKeys.DIAG_CLIENT, null)} ${input.client} · ` +
    `${say(MessageKeys.SETTINGS_PROTOCOL_VERSION, null)} ${input.protocol}`);
  lines.push(`${say(MessageKeys.DIAG_SYSTEM, null)} ${input.system}`);
  lines.push(`${say(MessageKeys.DIAG_CONNECTION, null)} ${input.origin} · ` +
    `${say(MessageKeys.DIAG_DEVICE_NAME, null)} ${input.deviceName}`);

  const state: string[] = [];
  state.push(say(linkKindKey(trouble.kind), null));
  state.push(say(MessageKeys.DIAG_FAILURES, `${trouble.attempts}`));
  state.push(say(MessageKeys.DIAG_SINCE, input.time(trouble.since)));
  if (trouble.lastGoodAt !== null) {
    state.push(say(MessageKeys.DIAG_LAST_ANSWER, input.time(trouble.lastGoodAt)));
  }
  lines.push(`${say(MessageKeys.DIAG_STATE, null)} ${state.join(' · ')}`);

  const cause: string[] = [];
  if (trouble.detail !== null) {
    cause.push(trouble.detail);
  }
  if (trouble.httpStatus !== null) {
    cause.push(`HTTP ${trouble.httpStatus}`);
  }
  if (trouble.code !== null) {
    cause.push(trouble.code);
  }
  lines.push(`${say(MessageKeys.DIAG_CAUSE, null)} ${cause.length === 0 ? '—' : cause.join(' · ')}`);

  lines.push(`${say(MessageKeys.DIAG_NETWORK, null)} ${input.network}`);
  const separator: string = isChinese(`${input.appName}${title}`) ? '；' : '; ';
  if (input.machines.length > 0) {
    lines.push(`${say(MessageKeys.DIAG_MACHINES, null)} ${input.machines.join(separator)}`);
  }
  if (input.attempts.length > 0) {
    const attempts: string[] = input.attempts.map((attempt: LinkAttempt) =>
    `${input.time(attempt.at)} ${say(linkKindKey(attempt.kind), null)}`);
    lines.push(`${say(MessageKeys.DIAG_ATTEMPTS, null)} ${attempts.join(separator)}`);
  }
  return lines.join('\n');
}

function isChinese(text: string): boolean {
  for (let index: number = 0; index < text.length; index += 1) {
    const code: number = text.charCodeAt(index);
    if (code >= 0x4e00 && code <= 0x9fff) {
      return true;
    }
  }
  return false;
}
