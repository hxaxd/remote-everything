import { util } from '@kit.ArkTS';
import { ServerPin } from '../model/Models';
import { AtomicFile } from '../store/AtomicFile';
import { CertificateVault } from './CertificateVault';
import { CredentialError } from '../model/Errors';
import { sha256HexOfText, utf8Hex, wipe } from '../model/Digest';
import { HuksVault, SealedCredential } from './HuksVault';
import { openCredential, OpenedCredential } from './Pkcs12';

export enum CredentialPresence {
  Present = 'present',
  Missing = 'missing'
}

export class StoredCredential {
  readonly keyUri: string;
  readonly fingerprint: string;

  constructor(keyUri: string, fingerprint: string) {
    this.keyUri = keyUri;
    this.fingerprint = fingerprint;
  }
}

export class CredentialMaterial {
  readonly archive: Uint8Array;
  readonly password: string;

  constructor(archive: Uint8Array, password: string) {
    this.archive = archive;
    this.password = password;
  }

  wipe(): void {
    wipe(this.archive);
  }
}

export class WebGatewayIdentity {
  readonly keyUri: string;
  readonly serverPin: ServerPin | null;

  constructor(keyUri: string, serverPin: ServerPin | null) {
    this.keyUri = keyUri;
    this.serverPin = serverPin;
  }
}

export class IdentityVault {
  private static readonly operations: Map<string, Promise<void>> = new Map<string, Promise<void>>();
  private static readonly versions: Map<string, number> = new Map<string, number>();
  version(origin: string): number { return IdentityVault.versions.get(origin) ?? 0; }
  private changed(origin: string): void { IdentityVault.versions.set(origin,this.version(origin) + 1); }
  private async serial<T>(origin: string, operation: () => Promise<T>): Promise<T> {
    const previous: Promise<void> = IdentityVault.operations.get(origin) ?? Promise.resolve();
    let release: () => void = (): void => {};
    const current: Promise<void> = new Promise<void>((resolve: () => void): void => { release = resolve; });
    IdentityVault.operations.set(origin,current);
    await previous;
    try { return await operation(); }
    finally { release(); if (IdentityVault.operations.get(origin) === current) { IdentityVault.operations.delete(origin); } }
  }
  private readonly huks: HuksVault = new HuksVault();
  private readonly certificates: CertificateVault = new CertificateVault();

  private static sealAlias(origin: string): string {
    return `remote_everything_credential_${sha256HexOfText(origin).substring(0, 32)}`;
  }

  private static legacySealAlias(origin: string): string {
    return `remote_everything_credential_${utf8Hex(origin).substring(0, 32)}`;
  }

  private static sealedFile(origin: string): string {
    return `identity/${AtomicFile.originKey(origin)}.sealed`;
  }

  private static activeFile(origin: string): string { return `identity/${AtomicFile.originKey(origin)}.active`; }
  private storageKey(origin: string): string { return AtomicFile.readText(IdentityVault.activeFile(origin)) ?? origin; }

  /** Commit a fully admitted credential without overwriting any stored key. */
  promote(origin: string, storageKey: string): string {
    const previous: string = this.storageKey(origin);
    AtomicFile.ensureDirectory('identity');
    AtomicFile.writeAtomic(IdentityVault.activeFile(origin), storageKey);
    this.changed(origin);
    return previous;
  }

  async retire(storageKey: string): Promise<void> {
    return this.serial(storageKey, (): Promise<void> => this.forgetLocked(storageKey));
  }

  static certificateAlias(origin: string): string {
    return CertificateVault.aliasFor(origin);
  }

  async adopt(origin: string, base64Pkcs12: string, credentialPassword: string,
    expectedFingerprint: string): Promise<StoredCredential> {
    this.changed(origin);
    return this.serial(origin, (): Promise<StoredCredential> => this.adoptLocked(origin,base64Pkcs12,credentialPassword,expectedFingerprint));
  }

  private async adoptLocked(origin: string, base64Pkcs12: string, credentialPassword: string,
    expectedFingerprint: string): Promise<StoredCredential> {
    let opened: OpenedCredential | null = null;
    try {
      opened = await openCredential(base64Pkcs12, credentialPassword, expectedFingerprint);
      const alias: string = IdentityVault.certificateAlias(origin);
      await this.certificates.uninstallAlias(alias);
      let keyUri: string;
      try {
        keyUri = await this.certificates.install(alias, opened.original, opened.originalPassword);
      } catch (directError) {
        keyUri = await this.certificates.install(alias, opened.reencoded, opened.devicePassword);
      }
      const sealed: Uint8Array = await this.huks.seal(IdentityVault.sealAlias(origin),
        this.associatedData(origin), opened.devicePassword, opened.reencoded);
      AtomicFile.ensureDirectory('identity');
      AtomicFile.writeBytesAtomic(IdentityVault.sealedFile(origin), sealed);
      return new StoredCredential(keyUri, opened.fingerprint);
    } finally {
      if (opened !== null) {
        opened.wipeOriginal();
      }
    }
  }

  async webIdentity(origin: string): Promise<string> {
    const storageKey: string = this.storageKey(origin);
    return this.serial(storageKey, (): Promise<string> => this.webIdentityLocked(storageKey));
  }

  private async webIdentityLocked(origin: string): Promise<string> {
    const alias: string = IdentityVault.certificateAlias(origin);
    const existing: string | null = await this.certificates.find(alias);
    if (existing !== null && await this.certificates.alive(existing)) {
      return existing;
    }
    const material: CredentialMaterial = await this.materialLocked(origin);
    try {
      return await this.certificates.install(alias, material.archive, material.password);
    } finally {
      material.wipe();
    }
  }

  async material(origin: string): Promise<CredentialMaterial> {
    const storageKey: string = this.storageKey(origin);
    return this.serial(storageKey, (): Promise<CredentialMaterial> => this.materialLocked(storageKey));
  }

  private async materialLocked(origin: string): Promise<CredentialMaterial> {
    const file: string = IdentityVault.sealedFile(origin);
    const sealed: Uint8Array | null = AtomicFile.readBytes(file);
    if (sealed === null) {
      throw new CredentialError('this gateway has no credential on this device');
    }
    const unwrapped: SealedCredential = await this.openSealed(origin, sealed);
    return new CredentialMaterial(unwrapped.archive, unwrapped.password);
  }

  // Older entries use the origin itself as the alias. Migrate on first successful read.
  private async openSealed(origin: string, sealed: Uint8Array): Promise<SealedCredential> {
    const alias: string = IdentityVault.sealAlias(origin);
    try {
      return await this.huks.unseal(alias, this.associatedData(origin), sealed);
    } catch (error) {
      const legacy: string = IdentityVault.legacySealAlias(origin);
      const unwrapped: SealedCredential = await this.huks.unseal(legacy, this.associatedData(origin), sealed);
      const resealed: Uint8Array = await this.huks.seal(alias, this.associatedData(origin),
        unwrapped.password, unwrapped.archive);
      AtomicFile.writeBytesAtomic(IdentityVault.sealedFile(origin), resealed);
      return unwrapped;
    }
  }

  async presence(origin: string): Promise<CredentialPresence> {
    try {
      const material: CredentialMaterial = await this.material(origin);
      material.wipe();
      return CredentialPresence.Present;
    } catch (error) {
      return CredentialPresence.Missing;
    }
  }

  async forget(origin: string): Promise<void> {
    this.changed(origin);
    const storageKey: string = this.storageKey(origin);
    await this.serial(storageKey, (): Promise<void> => this.forgetLocked(storageKey));
    if (this.storageKey(origin) === storageKey) { AtomicFile.removeWithTemporary(IdentityVault.activeFile(origin)); }
  }

  private async forgetLocked(origin: string): Promise<void> {
    await this.certificates.uninstallAlias(IdentityVault.certificateAlias(origin));
    await this.huks.destroy(IdentityVault.sealAlias(origin));
    await this.huks.destroy(IdentityVault.legacySealAlias(origin));
    AtomicFile.removeWithTemporary(IdentityVault.sealedFile(origin));
  }

  private associatedData(origin: string): Uint8Array {
    return new util.TextEncoder().encodeInto(`remote-everything:${origin}`);
  }
}
