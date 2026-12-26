import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Identity, ServerPin } from '../model/Models';
import { ClientError, CredentialError, ErrorCode } from '../model/Errors';
import { MessageKeys } from '../model/MessageKeys';
import { Activation, ProtocolClient } from '../api/ProtocolClient';
import { PairingAnswer } from '../api/Dto';
import { SettingsStore } from '../store/SettingsStore';
import { randomBytes } from '../model/Digest';
import { rfc3339EpochMs } from '../json/Strict';
import { IdentityVault, StoredCredential } from '../identity/IdentityVault';
import { SetupUri } from '../setup/SetupUri';
import { StagedSetup, StagedSetupStore } from './StagedSetup';

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'RemoteEverything';

function noteFailure(step: string, error: Object): void {
  let detail: string = '';
  if (error instanceof CredentialError) {
    detail = `credential: ${error.detail}`;
  } else if (error instanceof ClientError) {
    detail = `transport: ${error.message}`;
  } else {
    const named: Error = error as Error;
    detail = `${named.name ?? 'Error'}: ${named.message ?? ''}`;
  }
  hilog.error(LOG_DOMAIN, LOG_TAG, `pairing failed at ${step}: ${detail}`);
}

export enum PairingVerdict {
  Activated = 'activated',
  WaitingApproval = 'waitingApproval',
  Failed = 'failed'
}

export class PairingResult {
  readonly verdict: PairingVerdict;
  readonly errorKey: string | null;

  private constructor(verdict: PairingVerdict, errorKey: string | null) {
    this.verdict = verdict;
    this.errorKey = errorKey;
  }

  static activated(): PairingResult {
    return new PairingResult(PairingVerdict.Activated, null);
  }

  static waiting(errorKey: string | null): PairingResult {
    return new PairingResult(PairingVerdict.WaitingApproval, errorKey);
  }

  static failed(errorKey: string): PairingResult {
    return new PairingResult(PairingVerdict.Failed, errorKey);
  }
}

function newCredentialPassword(): string {
  const bytes: Uint8Array = randomBytes(32);
  let text: string = '';
  try {
    text = new util.Base64Helper().encodeToStringSync(bytes, util.Type.BASIC_URL_SAFE);
  } finally {
    bytes.fill(0);
  }
  return text.replace(/=+$/, '');
}

export class PairingService {
  private readonly attempts: Map<string, string[]> = new Map<string, string[]>();
  private readonly client: ProtocolClient;
  private readonly vault: IdentityVault;
  private readonly transaction: StagedSetupStore;
  private readonly identities: SettingsStore;
  private generation: number = 0;
  private currentInvitation: string = '';
  private cleanup: Promise<void> = Promise.resolve();

  cancelPending(): void {
    this.generation += 1;
    this.currentInvitation = '';
    this.attempts.clear();
    const records: StagedSetup[] = this.transaction.readAll();
    this.transaction.clear();
    this.client.releaseAll();
    const previous: Promise<void> = this.cleanup;
    this.cleanup = previous.then(async (): Promise<void> => {
      for (const staged of records) { await this.vault.forget(staged.credentialRef); }
    });
    this.cleanup.catch(() => {});
  }

  async discard(origin: string): Promise<boolean> {
    if (this.transaction.read(origin) === null) { return false; }
    this.cancelPending();
    await this.cleanup;
    return true;
  }

  constructor(client: ProtocolClient, vault: IdentityVault, transaction: StagedSetupStore,
    identities: SettingsStore) {
    this.client = client;
    this.vault = vault;
    this.transaction = transaction;
    this.identities = identities;
  }

  async pair(setup: SetupUri, deviceName: string): Promise<PairingResult> {
    const invitationKey: string = `${setup.origin}|${setup.invitation}`;
    if (this.currentInvitation !== invitationKey) { this.cancelPending(); this.currentInvitation = invitationKey; }
    const generation: number = this.generation;
    await this.cleanup;
    if (generation !== this.generation) { return PairingResult.failed(MessageKeys.ERROR_CLIENT); }
    const trimmedName: string = deviceName.trim();
    if (trimmedName.length === 0) {
      return PairingResult.failed(MessageKeys.PAIR_DEVICE_NAME_REQUIRED);
    }
    // Redemption consumes the invitation. Retry activation with the staged credential.
    const stagedBefore: StagedSetup | null = this.transaction.read(setup.origin);
    if (stagedBefore !== null && stagedBefore.origin === setup.origin) {
      if (!stagedBefore.expired) {
        return await this.resume(stagedBefore, setup.serverPin);
      }
      await this.transaction.discard(setup.origin);
    }
    const version: number = this.vault.version(setup.origin);
    const key: string = `${setup.invitation}|${setup.serverPin?.certFingerprint ?? ''}|${setup.serverPin?.publicKeyPin ?? ''}`;
    let attempt: string[] | undefined = this.attempts.get(setup.origin);
    if (attempt === undefined || attempt[0] !== key) {
      attempt = [key,newCredentialPassword(),trimmedName]; this.attempts.set(setup.origin,attempt);
    }
    const credentialPassword: string = attempt[1];
    let answer: PairingAnswer;
    try {
      answer = await this.client.pair(setup.origin, setup.invitation, attempt[2], credentialPassword, setup.serverPin);
    } catch (error) {
      noteFailure('redeem', error);
      return PairingResult.failed(MessageKeys.forFailure(error));
    }
    let stored: StoredCredential;
    if (generation !== this.generation || this.vault.version(setup.origin) !== version) { return PairingResult.failed(MessageKeys.ERROR_CLIENT); }
    const storageKey: string = `${setup.origin}#pending/${newCredentialPassword()}`;
    try {
      stored = await this.vault.adopt(storageKey, answer.credentialPkcs12, credentialPassword,
        answer.certificateFingerprint);
    } catch (error) {
      noteFailure('adopt', error);
      return PairingResult.failed(MessageKeys.forFailure(error));
    }
    if (generation !== this.generation || this.vault.version(setup.origin) !== version) {
      await this.vault.forget(storageKey);
      return PairingResult.failed(MessageKeys.ERROR_CLIENT);
    }
    this.attempts.delete(setup.origin);
    const staged: StagedSetup = new StagedSetup(setup.origin, setup.node, setup.nodeName, answer.deviceName,
      stored.fingerprint, storageKey, rfc3339EpochMs(answer.pendingExpiresAt), setup.serverPin);
    this.transaction.stage(staged);
    this.client.release(setup.origin);
    try {
      await this.client.connect(setup.origin, setup.serverPin, staged.credentialRef);
    } catch (error) {
      noteFailure('connect', error);
      return PairingResult.waiting(MessageKeys.forFailure(error));
    }
    return await this.activate(setup.origin, setup.node, setup.nodeName, setup.serverPin, staged);
  }

  async resume(staged: StagedSetup, serverPin: ServerPin | null): Promise<PairingResult> {
    if (staged.expired) {
      await this.transaction.discard(staged.origin);
      this.client.release(staged.origin);
      return PairingResult.failed(MessageKeys.forError(ErrorCode.InvitationExpired));
    }
    const effectivePin: ServerPin | null = staged.serverPin;
    try {
      await this.client.connect(staged.origin, effectivePin, staged.credentialRef);
    } catch (error) {
      if (this.transaction.read(staged.origin)?.credentialRef !== staged.credentialRef) {
        return PairingResult.failed(MessageKeys.ERROR_CLIENT);
      }
      if (error instanceof ClientError && error.code !== null &&
        (error.code === ErrorCode.Unauthorized || error.code === ErrorCode.InvitationDenied ||
         error.code === ErrorCode.InvitationExpired || error.code === ErrorCode.ActivationFailed ||
         error.code === ErrorCode.PairingFailed)) {
        await this.transaction.discard(staged.origin);
        this.client.release(staged.origin);
        return PairingResult.failed(MessageKeys.forFailure(error));
      }
      return PairingResult.waiting(MessageKeys.forFailure(error));
    }
    if (this.transaction.read(staged.origin)?.credentialRef !== staged.credentialRef) {
      return PairingResult.failed(MessageKeys.ERROR_CLIENT);
    }
    return await this.activate(staged.origin, staged.node, staged.nodeName, effectivePin, staged);
  }

  private async activate(origin: string, nodeId: string, nodeName: string, serverPin: ServerPin | null,
    staged: StagedSetup): Promise<PairingResult> {
    let activation: Activation;
    try {
      activation = await this.client.activate(origin, nodeId);
    } catch (error) {
      if (this.transaction.read(origin)?.credentialRef !== staged.credentialRef) {
        return PairingResult.failed(MessageKeys.ERROR_CLIENT);
      }
      if (error instanceof ClientError && error.code !== null &&
        (error.code === ErrorCode.Unauthorized || error.code === ErrorCode.InvitationDenied ||
         error.code === ErrorCode.InvitationExpired || error.code === ErrorCode.ActivationFailed ||
         error.code === ErrorCode.PairingFailed)) {
        await this.transaction.discard(origin);
        this.client.release(origin);
        return PairingResult.failed(MessageKeys.forFailure(error));
      }
      return PairingResult.waiting(MessageKeys.forFailure(error));
    }
    if (this.transaction.read(origin)?.credentialRef !== staged.credentialRef) {
      return PairingResult.failed(MessageKeys.ERROR_CLIENT);
    }
    if (activation.pending) {
      return PairingResult.waiting(null);
    }
    const failure: ClientError | null = activation.failure;
    if (failure !== null) {
      if (failure.code === ErrorCode.RateLimited || failure.code === ErrorCode.ServerBusy) {
        return PairingResult.waiting(MessageKeys.forError(failure.code));
      }
      if (failure.code === ErrorCode.InvitationDenied || failure.code === ErrorCode.InvitationExpired ||
        failure.code === ErrorCode.Unauthorized || failure.code === ErrorCode.ActivationFailed ||
        failure.code === ErrorCode.PairingFailed) {
        await this.transaction.discard(origin);
        this.client.release(origin);
        return PairingResult.failed(MessageKeys.forError(failure.code));
      }
      return PairingResult.waiting(failure.code === null
        ? MessageKeys.ERROR_NETWORK : MessageKeys.forError(failure.code));
    }
    const keyUri: string = await this.vault.webIdentity(staged.credentialRef);
    if (this.transaction.read(origin)?.credentialRef !== staged.credentialRef) {
      return PairingResult.failed(MessageKeys.ERROR_CLIENT);
    }
    this.promote(staged, nodeName, serverPin, keyUri);
    this.client.release(origin);
    return PairingResult.activated();
  }

  private promote(staged: StagedSetup, nodeName: string, serverPin: ServerPin | null, keyUri: string): Identity {
    const identity: Identity = new Identity(staged.origin, staged.deviceName,
      staged.certificateFingerprint, keyUri, serverPin, Date.now());
    const known: Identity[] = this.identities.readIdentities();
    const kept: Identity[] = known.map((entry: Identity) => entry.origin === staged.origin ? identity : entry);
    if (!known.some((entry: Identity) => entry.origin === staged.origin)) { kept.push(identity); }
    const previousStorage: string = this.vault.promote(staged.origin, staged.credentialRef);
    try { this.identities.writeIdentities(kept); }
    catch (error) {
      this.vault.promote(staged.origin, previousStorage);
      throw ClientError.client('the admitted connection could not be saved');
    }
    this.transaction.clear(staged.origin);
    if (previousStorage !== staged.credentialRef) { this.vault.retire(previousStorage).catch(() => {}); }
    return identity;
  }
}
