import { ServerPin } from '../model/Models';
import { base64Encode, sha256, toHex } from '../model/Digest';
import { certificateCoversHost, isCertificateValid, subjectPublicKeyInfo } from './Spki';

export enum PinVerdict {
  Trusted = 'trusted',
  Refused = 'refused'
}

export function certificateFingerprint(certificateDer: Uint8Array): string {
  return toHex(sha256(certificateDer));
}

export function publicKeyPin(certificateDer: Uint8Array): string | null {
  try {
    return base64Encode(sha256(subjectPublicKeyInfo(certificateDer)));
  } catch (error) {
    return null;
  }
}

export function certificateMatchesPin(certificateDer: Uint8Array, pin: ServerPin, host?: string): boolean {
  if (!isCertificateValid(certificateDer)) {
    return false;
  }
  if (host && !certificateCoversHost(certificateDer, host)) {
    return false;
  }
  if (certificateFingerprint(certificateDer) === pin.certFingerprint) {
    return true;
  }
  const key: string | null = publicKeyPin(certificateDer);
  return key !== null && key === pin.publicKeyPin;
}

export function chainMatchesPin(chain: Uint8Array[], pin: ServerPin, host?: string): PinVerdict {
  if (chain.length === 0) {
    return PinVerdict.Refused;
  }
  return certificateMatchesPin(chain[0], pin, host) ? PinVerdict.Trusted : PinVerdict.Refused;
}
