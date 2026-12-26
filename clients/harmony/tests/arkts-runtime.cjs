// Run ArkTS controllers on the host with platform services substituted.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const ts = require(require.resolve('typescript', { paths: [path.resolve(__dirname, '../../behavior')] }));
const root = path.resolve(__dirname, '../entry/src/main/ets');
function runtime(extra = {}, kits = {}) {
  const modules = new Map(),
    timers = new Map();
  let serial = 0,
    now = Date.now();
  class Clock extends Date {
    static now() {
      return now;
    }
  }
  const context = vm.createContext({
    console,
    Promise,
    Map,
    Set,
    Date: Clock,
    Error,
    RegExp,
    Number,
    JSON,
    Uint8Array,
    ArrayBuffer,
    ObservedV2: (c) => c,
    Trace: () => {},
    setTimeout: (f, ms) => {
      const id = ++serial;
      timers.set(id, { f, at: now + ms });
      return id;
    },
    clearTimeout: (id) => timers.delete(id),
  });
  function load(relative) {
    const file = path.resolve(root, relative.endsWith('.ets') ? relative : relative + '.ets');
    if (extra[file]) return extra[file];
    if (file.endsWith(path.normalize('app/ui/Components.ets'))) return { palette: () => ({}) };
    if (file.endsWith(path.normalize('core/model/Digest.ets')))
      return {
        randomBytes: (n) => new Uint8Array(crypto.randomBytes(n)),
        sha256HexOfText: (s) => crypto.createHash('sha256').update(s).digest('hex'),
        sha256: (bytes) => new Uint8Array(crypto.createHash('sha256').update(bytes).digest()),
        toHex: (bytes) => Buffer.from(bytes).toString('hex'),
        base64Encode: (bytes) => Buffer.from(bytes).toString('base64'),
        utf8: (s) => new Uint8Array(Buffer.from(s)),
        utf8Hex: (s) => Buffer.from(s).toString('hex'),
        wipe: (b) => b.fill(0),
      };
    if (modules.has(file)) return modules.get(file).exports;
    const module = { exports: {} };
    modules.set(file, module);
    const source = fs.readFileSync(file, 'utf8');
    const js = ts.transpileModule(source, {
      compilerOptions: {
        target: ts.ScriptTarget.ES2020,
        module: ts.ModuleKind.CommonJS,
        experimentalDecorators: true,
      },
    }).outputText;
    const req = (name) =>
      kits[name] ||
      (name.startsWith('@kit.')
        ? {
            util: {
              Base64Helper: class {
                encodeToStringSync(bytes) {
                  return Buffer.from(bytes).toString('base64url');
                }
              },
              Type: { BASIC_URL_SAFE: 1 },
            },
            hilog: { error: () => {} },
          }
        : name.startsWith('.')
          ? load(path.resolve(path.dirname(file), name + '.ets'))
          : require(name));
    vm.runInContext('(function(exports,require,module){' + js + '\n})', context, { filename: file })(
      module.exports,
      req,
      module
    );
    return module.exports;
  }
  return {
    load,
    timers,
    elapse(ms) {
      now += ms;
    },
    async next() {
      const entry = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
      assert(entry, 'expected a scheduled poll');
      timers.delete(entry[0]);
      now = entry[1].at;
      await entry[1].f();
      await Promise.resolve();
    },
  };
}
const deferred = () => {
  let resolve;
  const promise = new Promise((r) => (resolve = r));
  return { promise, resolve };
};
const flush = async () => {
  for (let turn = 0; turn < 12; turn++) await Promise.resolve();
};
const moduleKey = (relative) => path.resolve(root, relative + '.ets');

module.exports = { runtime, moduleKey, deferred, flush };
