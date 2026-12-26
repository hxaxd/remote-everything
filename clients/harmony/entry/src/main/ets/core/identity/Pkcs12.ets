import { cert } from '@kit.DeviceCertificateKit';
import { base64Decode, base64Encode, randomBytes, sha256Hex, wipe } from '../model/Digest';
import { CredentialError } from '../model/Errors';

// The certificate manager caps the size of each imported credential.
export const MAX_CREDENTIAL_BYTES = 20480;

const DEVICE_PASSWORD_BYTES = 24;

export class OpenedCredential {
  readonly original: Uint8Array;
  readonly originalPassword: string;
  readonly reencoded: Uint8Array;
  readonly devicePassword: string;
  readonly fingerprint: string;

  constructor(original: Uint8Array, originalPassword: string, reencoded: Uint8Array, devicePassword: string,
    fingerprint: string) {
    this.original = original;
    this.originalPassword = originalPassword;
    this.reencoded = reencoded;
    this.devicePassword = devicePassword;
    this.fingerprint = fingerprint;
  }

  wipeOriginal(): void {
    wipe(this.original);
  }
}

export function newDevicePassword(): string {
  return base64Encode(randomBytes(DEVICE_PASSWORD_BYTES));
}

function decodeArchive(encoded: string, what: string): Uint8Array {
  try {
    return base64Decode(encoded.trim());
  } catch (error) {
    throw new CredentialError(`${what} is not base64`);
  }
}

export async function openCredential(base64Pkcs12: string, credentialPassword: string,
  expectedFingerprint: string): Promise<OpenedCredential> {
  const original: Uint8Array = decodeArchive(base64Pkcs12, 'the pairing credential');
  let parsed: cert.Pkcs12Data;
  try {
    parsed = cert.parsePkcs12(original, { password: credentialPassword, needsPrivateKey: true });
  } catch (error) {
    throw new CredentialError('the pairing credential could not be opened');
  }
  const certificate: cert.X509Cert | undefined = parsed.cert;
  if (certificate === undefined || parsed.privateKey === undefined) {
    throw new CredentialError('the pairing credential carries no certificate and key');
  }
  let fingerprint: string;
  try {
    const encoded: cert.EncodingBlob = await certificate.getEncoded();
    fingerprint = sha256Hex(encoded.data);
  } catch (error) {
    throw new CredentialError('the issued certificate could not be read');
  }
  if (fingerprint !== expectedFingerprint.toLowerCase()) {
    throw new CredentialError('the issued certificate is not the one the gateway named');
  }

  const devicePassword: string = newDevicePassword();
  let reencoded: Uint8Array;
  try {
    reencoded = cert.createPkcs12Sync(parsed, {
      password: devicePassword,
      encryptCert: true,
      macSaltLen: 16,
      macIterations: 2048
    });
  } catch (error) {
    throw new CredentialError('the credential could not be re-encoded for this device');
  }
  if (reencoded.length > MAX_CREDENTIAL_BYTES) {
    throw new CredentialError('the credential is larger than the certificate manager accepts');
  }
  return new OpenedCredential(original, credentialPassword, reencoded, devicePassword, fingerprint);
}

export function repack(p12: Uint8Array, password: string): Uint8Array {
  let parsed: cert.Pkcs12Data;
  try {
    parsed = cert.parsePkcs12(p12, { password: password, needsPrivateKey: true });
  } catch (error) {
    throw new CredentialError('a stored credential could not be opened');
  }
  let reencoded: Uint8Array;
  try {
    reencoded = cert.createPkcs12Sync(parsed, {
      password: password,
      encryptCert: true,
      macSaltLen: 16,
      macIterations: 2048
    });
  } catch (error) {
    throw new CredentialError('a stored credential could not be re-encoded');
  }
  if (reencoded.length > MAX_CREDENTIAL_BYTES) {
    throw new CredentialError('a stored credential is larger than the certificate manager accepts');
  }
  return reencoded;
}
