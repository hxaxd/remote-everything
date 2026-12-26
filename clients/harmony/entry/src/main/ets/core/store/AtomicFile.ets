import { fileIo as fs } from '@kit.CoreFileKit';
import { JsonError } from '../json/Strict';

export class AtomicFileError extends Error {
  constructor(detail: string) {
    super(detail);
  }
}

function closeQuietly(file: fs.File | null): void {
  if (file === null) {
    return;
  }
  try {
    fs.closeSync(file);
  } catch (error) {
  }
}

export class AtomicFile {
  private static root: string = '';

  static init(filesDir: string): void {
    AtomicFile.root = filesDir;
  }

  static get isReady(): boolean {
    return AtomicFile.root !== '';
  }

  static path(relative: string): string {
    if (AtomicFile.root === '') {
      throw new JsonError('the file store was used before it was initialised');
    }
    return `${AtomicFile.root}/${relative}`;
  }

  static exists(relative: string): boolean {
    try {
      return fs.accessSync(AtomicFile.path(relative));
    } catch (error) {
      return false;
    }
  }

  static ensureDirectory(relative: string): string {
    const full: string = AtomicFile.path(relative);
    try {
      if (!fs.accessSync(full)) {
        fs.mkdirSync(full, true);
      }
      return full;
    } catch (error) {
      throw new AtomicFileError(`the directory ${relative} could not be created`);
    }
  }

  static readText(relative: string): string | null {
    try {
      return fs.readTextSync(AtomicFile.path(relative));
    } catch (error) {
      return null;
    }
  }

  static readBytes(relative: string): Uint8Array | null {
    const full: string = AtomicFile.path(relative);
    let file: fs.File | null = null;
    try {
      const size: number = fs.statSync(full).size;
      if (size <= 0) {
        return null;
      }
      file = fs.openSync(full, fs.OpenMode.READ_ONLY);
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      if (fs.readSync(file.fd, buffer) !== size) {
        return null;
      }
      return new Uint8Array(buffer);
    } catch (error) {
      return null;
    } finally {
      closeQuietly(file);
    }
  }

  static writeAtomic(relative: string, contents: string): void {
    AtomicFile.write(relative, contents, false);
  }

  static writeBytesAtomic(relative: string, contents: Uint8Array): void {
    AtomicFile.write(relative, contents, true);
  }

  private static write(relative: string, contents: string | Uint8Array, binary: boolean): void {
    const full: string = AtomicFile.path(relative);
    const temporary: string = `${full}.tmp`;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(temporary, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      if (binary) {
        fs.writeSync(file.fd, (contents as Uint8Array).buffer as ArrayBuffer);
      } else {
        fs.writeSync(file.fd, contents as string);
      }
      fs.fsyncSync(file.fd);
    } catch (error) {
      closeQuietly(file);
      AtomicFile.remove(`${relative}.tmp`);
      throw new AtomicFileError(`the document ${relative} could not be written`);
    }
    closeQuietly(file);
    try {
      fs.renameSync(temporary, full);
    } catch (error) {
      AtomicFile.remove(`${relative}.tmp`);
      throw new AtomicFileError(`the document ${relative} could not be replaced`);
    }
  }

  static remove(relative: string): void {
    try {
      fs.unlinkSync(AtomicFile.path(relative));
    } catch (error) {
    }
  }

  static removeWithTemporary(relative: string): void {
    AtomicFile.remove(relative);
    AtomicFile.remove(`${relative}.tmp`);
  }

  static originKey(origin: string): string {
    let text: string = '';
    for (let index: number = 0; index < origin.length; index += 1) {
      const code: number = origin.charCodeAt(index);
      text += '0123456789abcdef'.charAt((code >> 4) & 0x0f);
      text += '0123456789abcdef'.charAt(code & 0x0f);
    }
    return text;
  }
}
