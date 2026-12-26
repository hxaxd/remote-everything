export class JsonError extends Error {
  constructor(message: string) {
    super(message);
  }
}

export function isJsonObject(value: Object | undefined): boolean {
  return value !== undefined && value !== null && typeof value === 'object' && !Array.isArray(value);
}

export class JsonReader {
  private readonly record: Record<string, Object>;
  private readonly what: string;

  private constructor(record: Record<string, Object>, what: string) {
    this.record = record;
    this.what = what;
  }

  static parse(text: string, what: string): JsonReader {
    let parsed: Object;
    try {
      parsed = JSON.parse(text) as Object;
    } catch (error) {
      throw new JsonError(`${what} is not JSON`);
    }
    if (!isJsonObject(parsed)) {
      throw new JsonError(`${what} is not a JSON object`);
    }
    return new JsonReader(parsed as Record<string, Object>, what);
  }

  static of(value: Object, what: string): JsonReader {
    if (!isJsonObject(value)) {
      throw new JsonError(`${what} is not a JSON object`);
    }
    return new JsonReader(value as Record<string, Object>, what);
  }

  context(): string {
    return this.what;
  }

  json(): string {
    return JSON.stringify(this.record);
  }

  has(name: string): boolean {
    return this.record[name] !== undefined;
  }

  rejectUnknown(allowed: string[]): void {
    const names: string[] = Object.keys(this.record);
    for (const name of names) {
      if (!allowed.includes(name)) {
        throw new JsonError(`${this.what} carries an unknown field ${name}`);
      }
    }
  }

  string(name: string): string {
    const value: Object | undefined = this.record[name];
    if (typeof value !== 'string') {
      throw new JsonError(`${this.what}.${name} is not a string`);
    }
    return value;
  }

  optionalString(name: string): string | null {
    const value: Object | undefined = this.record[name];
    if (value === undefined || value === null) {
      return null;
    }
    if (typeof value !== 'string') {
      throw new JsonError(`${this.what}.${name} is not a string`);
    }
    return value;
  }

  bool(name: string): boolean {
    const value: Object | undefined = this.record[name];
    if (typeof value !== 'boolean') {
      throw new JsonError(`${this.what}.${name} is not a boolean`);
    }
    return value;
  }

  optionalBool(name: string): boolean | null {
    const value: Object | undefined = this.record[name];
    if (value === undefined || value === null) {
      return null;
    }
    if (typeof value !== 'boolean') {
      throw new JsonError(`${this.what}.${name} is not a boolean`);
    }
    return value;
  }

  number(name: string): number {
    const value: Object | undefined = this.record[name];
    if (typeof value !== 'number' || !Number.isFinite(value)) {
      throw new JsonError(`${this.what}.${name} is not a number`);
    }
    return value;
  }

  optionalNumber(name: string): number | null {
    const value: Object | undefined = this.record[name];
    if (value === undefined || value === null) {
      return null;
    }
    if (typeof value !== 'number' || !Number.isFinite(value)) {
      throw new JsonError(`${this.what}.${name} is not a number`);
    }
    return value;
  }

  array(name: string): Object[] {
    const value: Object | undefined = this.record[name];
    if (!Array.isArray(value)) {
      throw new JsonError(`${this.what}.${name} is not an array`);
    }
    return value as Object[];
  }

  optionalArray(name: string): Object[] | null {
    const value: Object | undefined = this.record[name];
    if (value === undefined || value === null) {
      return null;
    }
    if (!Array.isArray(value)) {
      throw new JsonError(`${this.what}.${name} is not an array`);
    }
    return value as Object[];
  }

  object(name: string): JsonReader {
    const value: Object | undefined = this.record[name];
    if (!isJsonObject(value)) {
      throw new JsonError(`${this.what}.${name} is not an object`);
    }
    return JsonReader.of(value as Object, `${this.what}.${name}`);
  }

  optionalObject(name: string): JsonReader | null {
    const value: Object | undefined = this.record[name];
    if (value === undefined || value === null) {
      return null;
    }
    if (!isJsonObject(value)) {
      throw new JsonError(`${this.what}.${name} is not an object`);
    }
    return JsonReader.of(value as Object, `${this.what}.${name}`);
  }

  enumValue(name: string, allowed: string[]): string {
    const value: string = this.string(name);
    if (!allowed.includes(value)) {
      throw new JsonError(`${this.what}.${name} has an unknown value`);
    }
    return value;
  }

  pattern(name: string, expression: RegExp): string {
    const value: string = this.string(name);
    if (!expression.test(value)) {
      throw new JsonError(`${this.what}.${name} is malformed`);
    }
    return value;
  }
}

// Count Unicode code points to match the server.
export function codePoints(value: string): number {
  let count: number = 0;
  for (let i = 0; i < value.length; i++) {
    const code: number = value.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < value.length) {
      const next: number = value.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        i++;
      }
    }
    count++;
  }
  return count;
}

export function hasNoControlCharacters(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code: number = value.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) {
      return false;
    }
  }
  return true;
}

export function isBase64(value: string): boolean {
  if (value.length === 0 || value.length % 4 !== 0) {
    return false;
  }
  return /^[A-Za-z0-9+/]*={0,2}$/.test(value);
}

const RFC3339 = new RegExp(
  '^(\\d{4})-(\\d{2})-(\\d{2})[Tt](\\d{2}):(\\d{2}):(\\d{2})(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$');

export function rfc3339EpochMs(value: string): number {
  const matched = RFC3339.exec(value);
  if (matched === null) {
    throw new JsonError('the value is not an RFC 3339 date-time');
  }
  const year: number = Number.parseInt(matched[1], 10);
  const month: number = Number.parseInt(matched[2], 10);
  const day: number = Number.parseInt(matched[3], 10);
  const hour: number = Number.parseInt(matched[4], 10);
  const minute: number = Number.parseInt(matched[5], 10);
  const second: number = Number.parseInt(matched[6], 10);
  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 59) {
    throw new JsonError('the date-time names a time that does not exist');
  }
  const daysInMonth: number = new Date(Date.UTC(year, month, 0)).getUTCDate();
  if (day < 1 || day > daysInMonth) {
    throw new JsonError('the date-time names a day that does not exist');
  }
  let offsetMs: number = 0;
  const zone: string = matched[8];
  if (zone !== 'Z' && zone !== 'z') {
    const offsetHours: number = Number.parseInt(zone.substring(1, 3), 10);
    const offsetMinutes: number = Number.parseInt(zone.substring(4, 6), 10);
    if (offsetHours > 23 || offsetMinutes > 59) {
      throw new JsonError('the date-time names an offset that does not exist');
    }
    offsetMs = (offsetHours * 3600 + offsetMinutes * 60) * 1000;
    if (zone.startsWith('-')) {
      offsetMs = -offsetMs;
    }
  }
  const fractionMs: number =
    matched[7] === undefined ? 0 : Math.round(Number.parseFloat(`0${matched[7]}`) * 1000);
  return Date.UTC(year, month - 1, day, hour, minute, second) + fractionMs - offsetMs;
}

export function isRfc3339(value: string): boolean {
  try {
    rfc3339EpochMs(value);
    return true;
  } catch (error) {
    return false;
  }
}

export function isLaunchFragment(value: string): boolean {
  return value.length === 0 || (value.startsWith('#') && codePoints(value) <= 2048);
}

export function isVersionName(value: string): boolean {
  const parts: string[] = value.split('.');
  if (parts.length !== 3) {
    return false;
  }
  for (const part of parts) {
    if (part.length === 0) {
      return false;
    }
    for (let i = 0; i < part.length; i++) {
      if (part.charCodeAt(i) < 0x30 || part.charCodeAt(i) > 0x39) {
        return false;
      }
    }
  }
  return true;
}
