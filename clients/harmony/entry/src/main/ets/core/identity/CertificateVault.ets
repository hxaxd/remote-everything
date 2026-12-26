import { certificateManager } from '@kit.DeviceCertificateKit';
import { sha256HexOfText } from '../model/Digest';
import { CredentialError } from '../model/Errors';

export class CertificateVault {
  static aliasFor(origin: string): string {
    return sha256HexOfText(origin).substring(0, 32);
  }

  async find(alias: string): Promise<string | null> {
    try {
      const result: certificateManager.CMResult = await certificateManager.getPrivateCertificates();
      const list: certificateManager.CredentialAbstract[] | undefined = result.credentialList;
      if (list === undefined) {
        return null;
      }
      for (const credential of list) {
        if (credential.alias === alias && credential.keyUri !== undefined && credential.keyUri !== '') {
          return credential.keyUri;
        }
      }
      return null;
    } catch (error) {
      return null;
    }
  }

  async alive(keyUri: string): Promise<boolean> {
    if (keyUri === '') {
      return false;
    }
    try {
      const result: certificateManager.CMResult = await certificateManager.getPrivateCertificate(keyUri);
      const list: certificateManager.CertAbstract[] | undefined = result.certList;
      return list !== undefined && list.length > 0;
    } catch (error) {
      return false;
    }
  }

  async install(alias: string, archive: Uint8Array, password: string): Promise<string> {
    const first: string | null = await this.attempt(alias, archive, password);
    if (first !== null) {
      return first;
    }
    const existing: string | null = await this.find(alias);
    if (existing !== null) {
      await this.uninstall(existing);
    }
    const second: string | null = await this.attempt(alias, archive, password);
    if (second !== null) {
      return second;
    }
    throw new CredentialError('the certificate could not be installed');
  }

  private async attempt(alias: string, archive: Uint8Array, password: string): Promise<string | null> {
    try {
      await certificateManager.installPrivateCertificate(archive, password, alias);
    } catch (error) {
    }
    return await this.find(alias);
  }

  async uninstall(keyUri: string): Promise<void> {
    try {
      await certificateManager.uninstallPrivateCertificate(keyUri);
    } catch (error) {
    }
  }

  async uninstallAlias(alias: string): Promise<void> {
    const keyUri: string | null = await this.find(alias);
    if (keyUri !== null) {
      await this.uninstall(keyUri);
    }
  }
}
