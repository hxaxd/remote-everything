import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { cert } from '@kit.DeviceCertificateKit';
import { ServerPin } from '../model/Models';
import { certificateMatchesPin } from './Pinning';

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'RemoteEverything';

let lastPinReason: string | null = null;

export function lastPinFailureReason(): string | null {
  return lastPinReason;
}

interface PinnedDecision {
  readonly accepted: boolean;
  readonly reason: string;
}

function pemToDer(pem: string): Uint8Array | null {
  const begin: number = pem.indexOf('-----BEGIN CERTIFICATE-----');
  const end: number = pem.indexOf('-----END CERTIFICATE-----');
  if (begin < 0 || end < 0 || end <= begin) {
    return null;
  }
  const body: string = pem.substring(begin + '-----BEGIN CERTIFICATE-----'.length, end).replace(/\s+/g, '');
  try {
    const helper: util.Base64Helper = new util.Base64Helper();
    return helper.decodeSync(body, util.Type.BASIC);
  } catch (error) {
    return null;
  }
}

function pinDecision(chainPem: string[], pin: ServerPin, host?: string): PinnedDecision {
  if (chainPem.length === 0) {
    return { accepted: false, reason: 'the gateway presented no certificate' };
  }
  const leaf: Uint8Array | null = pemToDer(chainPem[0]);
  if (leaf === null) {
    return { accepted: false, reason: 'the gateway certificate could not be read' };
  }
  if (certificateMatchesPin(leaf, pin, host)) {
    return { accepted: true, reason: 'the certificate this device was told to expect' };
  }
  return { accepted: false, reason: 'the gateway presents a certificate this device was not told to expect' };
}

// Platform builds return either a two-digit or a four-digit UTC year.
function stampDigits(value: string): string {
  let digits: string = '';
  for (let index: number = 0; index < value.length; index += 1) {
    const character: string = value.charAt(index);
    if (character >= '0' && character <= '9') {
      digits += character;
    }
  }
  if (digits.length === 12) {
    digits = `20${digits}`;
  }
  return digits;
}

function utcStampNow(): string {
  const now: Date = new Date();
  const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
  return `${now.getUTCFullYear()}${pad(now.getUTCMonth() + 1)}${pad(now.getUTCDate())}` +
    `${pad(now.getUTCHours())}${pad(now.getUTCMinutes())}${pad(now.getUTCSeconds())}`;
}

function withinValidity(notBefore: string, notAfter: string): boolean {
  const from: string = stampDigits(notBefore);
  const to: string = stampDigits(notAfter);
  if (from.length === 0 || to.length === 0) {
    return true;
  }
  const now: string = stampDigits(utcStampNow());
  return now >= from && now <= to;
}

export function anonymousSecurity(pin: ServerPin | null, host?: string): rcp.SecurityConfiguration {
  if (pin === null) {
    const plain: rcp.SecurityConfiguration = { remoteValidation: 'system' };
    return plain;
  }
  return pinnedSecurity(pin, host);
}

export function pinnedSecurity(pin: ServerPin, host?: string): rcp.SecurityConfiguration {
  const validate: rcp.ValidationCallback = (context: rcp.ValidationContext): boolean => {
    if (!pinDecision(context.pemCerts, pin, host).accepted) {
      const reason: string = pinDecision(context.pemCerts, pin, host).reason;
      lastPinReason = reason;
      hilog.error(LOG_DOMAIN, LOG_TAG,
        `pinned validation refused: ${reason}; pem=${context.pemCerts.length} x509=${context.x509Certs.length} host=${host ?? ''}`);
      return false;
    }
    if (context.x509Certs.length === 0) {
      return true;
    }
    let notBefore: string = '';
    let notAfter: string = '';
    let within: boolean = true;
    try {
      notBefore = context.x509Certs[0].getNotBeforeTime();
      notAfter = context.x509Certs[0].getNotAfterTime();
      within = withinValidity(notBefore, notAfter);
    } catch (error) {
      within = true;
    }
    if (!within) {
      lastPinReason = 'the gateway certificate is outside its validity window';
      hilog.error(LOG_DOMAIN, LOG_TAG,
        `pinned validation refused: certificate outside its validity window; notBefore=${notBefore} notAfter=${notAfter}`);
    }
    return within;
  };
  const security: rcp.SecurityConfiguration = {
    remoteValidation: validate
  };
  return security;
}
