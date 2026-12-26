export enum ErrorCode {
  NodeRequired = 'node_required',
  Unauthorized = 'unauthorized',
  InvitationDenied = 'invitation_denied',
  InvitationExpired = 'invitation_expired',
  ApprovalPending = 'approval_pending',
  NodeNotFound = 'node_not_found',
  AppNotFound = 'app_not_found',
  NotFound = 'not_found',
  Forbidden = 'forbidden',
  ComputerOffline = 'computer_offline',
  ActivationFailed = 'activation_failed',
  InvalidDeviceName = 'invalid_device_name',
  InvalidCredentialPassword = 'invalid_credential_password',
  InvalidBody = 'invalid_body',
  InvalidJson = 'invalid_json',
  RateLimited = 'rate_limited',
  ServerBusy = 'server_busy',
  PairingFailed = 'pairing_failed',
  InternalError = 'internal_error'
}

const WIRE_CODES: string[] = [
  'node_required',
  'unauthorized',
  'invitation_denied',
  'invitation_expired',
  'approval_pending',
  'node_not_found',
  'app_not_found',
  'not_found',
  'forbidden',
  'computer_offline',
  'activation_failed',
  'invalid_device_name',
  'invalid_credential_password',
  'invalid_body',
  'invalid_json',
  'rate_limited',
  'server_busy',
  'pairing_failed',
  'internal_error'
];

export function parseErrorCode(value: string): ErrorCode | null {
  if (!WIRE_CODES.includes(value)) {
    return null;
  }
  return value as ErrorCode;
}

export class NetworkError extends Error {
  constructor(detail: string) {
    super(detail);
    this.name = 'NetworkError';
  }
}

export class WireProtocolError extends Error {
  constructor(detail: string) {
    super(detail);
    this.name = 'WireProtocolError';
  }
}

export class CredentialError extends Error {
  readonly detail: string;

  constructor(detail: string) {
    super(detail);
    this.detail = detail;
  }
}

export enum FailureSide {
  Wire = 'wire',
  Client = 'client'
}

export class ClientError extends Error {
  readonly code: ErrorCode | null;
  readonly httpStatus: number;
  readonly retryAfterMs: number;
  readonly side: FailureSide;

  constructor(code: ErrorCode | null, httpStatus: number, detail: string, retryAfterMs: number = 0,
              side: FailureSide = FailureSide.Wire) {
    super(detail);
    this.name = 'ClientError';
    this.code = code;
    this.httpStatus = httpStatus;
    this.retryAfterMs = retryAfterMs;
    this.side = side;
  }

  static transport(detail: string): ClientError {
    return new ClientError(null, 0, detail);
  }

  static refusal(code: ErrorCode, httpStatus: number, detail: string = '', retryAfterMs: number = 0): ClientError {
    return new ClientError(code, httpStatus, detail || `refused: ${code}`, retryAfterMs);
  }

  static client(detail: string): ClientError {
    return new ClientError(null, 0, detail, 0, FailureSide.Client);
  }

  get isTransport(): boolean {
    return this.code === null;
  }

  get isApprovalPending(): boolean {
    return this.code === ErrorCode.ApprovalPending;
  }
}
