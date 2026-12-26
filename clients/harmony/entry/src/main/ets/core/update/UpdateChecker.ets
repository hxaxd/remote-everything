import { JsonReader, isVersionName } from '../json/Strict';

export const RELEASE_URL = 'https://raw.githubusercontent.com/hxaxd/remote-everything/main/clients/release.json';

export class ReleaseManifest {
  readonly versionName: string;
  readonly buildNumber: number;
  readonly protocolVersion: number;

  constructor(versionName: string, buildNumber: number, protocolVersion: number) {
    this.versionName = versionName;
    this.buildNumber = buildNumber;
    this.protocolVersion = protocolVersion;
  }
}

export enum UpdateVerdict {
  UpToDate = 'upToDate',
  Available = 'available',
  ProtocolChanged = 'protocolChanged',
  Unreachable = 'unreachable'
}

export class UpdateCheck {
  readonly verdict: UpdateVerdict;
  readonly versionName: string;
  readonly buildNumber: number;

  constructor(verdict: UpdateVerdict, versionName: string, buildNumber: number) {
    this.verdict = verdict;
    this.versionName = versionName;
    this.buildNumber = buildNumber;
  }

  static unreachable(): UpdateCheck {
    return new UpdateCheck(UpdateVerdict.Unreachable, '', 0);
  }
}

export function decodeRelease(text: string): ReleaseManifest {
  const reader: JsonReader = JsonReader.parse(text, 'the release manifest');
  reader.rejectUnknown(['schema', 'versionName', 'buildNumber', 'protocolVersion', 'minimumPlatforms']);
  if (reader.number('schema') !== 1) {
    throw new Error('the release manifest is not the one this client reads');
  }
  const versionName: string = reader.string('versionName');
  if (!isVersionName(versionName)) {
    throw new Error('the release manifest does not name a version');
  }
  const buildNumber: number = reader.number('buildNumber');
  const protocolVersion: number = reader.number('protocolVersion');
  if (!Number.isSafeInteger(buildNumber) || !Number.isSafeInteger(protocolVersion) || buildNumber < 1 || protocolVersion < 1) {
    throw new Error('the release manifest is not a monotone build');
  }
  const platforms: JsonReader = reader.object('minimumPlatforms');
  platforms.rejectUnknown(['androidSdk', 'ios', 'harmonyApi']);
  const androidSdk: number = platforms.number('androidSdk');
  if (!Number.isInteger(androidSdk)) {
    throw new Error('the release manifest names a fractional Android SDK');
  }
  platforms.string('ios');
  platforms.string('harmonyApi');
  return new ReleaseManifest(versionName, buildNumber, protocolVersion);
}

export function verdictFor(manifest: ReleaseManifest, buildNumber: number, protocolVersion: number): UpdateCheck {
  if (manifest.protocolVersion !== protocolVersion) {
    return new UpdateCheck(UpdateVerdict.ProtocolChanged, manifest.versionName, manifest.buildNumber);
  }
  if (manifest.buildNumber > buildNumber) {
    return new UpdateCheck(UpdateVerdict.Available, manifest.versionName, manifest.buildNumber);
  }
  return new UpdateCheck(UpdateVerdict.UpToDate, manifest.versionName, manifest.buildNumber);
}
