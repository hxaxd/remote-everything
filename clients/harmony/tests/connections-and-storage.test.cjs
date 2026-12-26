const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { runtime, moduleKey, deferred } = require('./arkts-runtime.cjs');

test('an interrupted file replacement keeps the last saved document', () => {
  const directory = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 're-store-'));
  let writable = true;
  const fileIo = {
    OpenMode: { READ_WRITE: fs.constants.O_RDWR, CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC },
    openSync: (file, flags) => ({ fd: fs.openSync(file, flags) }),
    writeSync: fs.writeSync,
    fsyncSync: fs.fsyncSync,
    closeSync: (file) => fs.closeSync(file.fd),
    renameSync: (from, to) => {
      if (!writable) throw new Error('replacement refused');
      fs.renameSync(from, to);
    },
    accessSync: fs.existsSync,
    readTextSync: (file) => fs.readFileSync(file, 'utf8'),
    unlinkSync: fs.unlinkSync,
  };
  try {
    const { AtomicFile } = runtime({}, { '@kit.CoreFileKit': { fileIo } }).load('core/store/AtomicFile');
    AtomicFile.init(directory);
    AtomicFile.writeAtomic('settings.json', 'first');
    AtomicFile.writeAtomic('settings.json', 'second');
    writable = false;
    assert.throws(() => AtomicFile.writeAtomic('settings.json', 'lost'));
    assert.equal(AtomicFile.readText('settings.json'), 'second');
    writable = true;
    AtomicFile.writeAtomic('settings.json', 'next');
    assert.equal(AtomicFile.readText('settings.json'), 'next');
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test('Replacing a gateway connection while a request is opening', async (t) => {
  class Transport {
    constructor() {
      this.sessions = new Map();
      this.liveClosures = 0;
      Transport.instance = this;
    }
    has(origin) {
      return this.sessions.has(origin);
    }
    open(origin, identity) {
      this.sessions.set(origin, identity);
    }
    close(origin) {
      if (this.sessions.has(origin)) this.liveClosures++;
      this.sessions.delete(origin);
    }
    closeAll() {
      this.sessions.clear();
    }
  }
  class SessionIdentity {
    constructor(archive, password, pin) {
      Object.assign(this, { archive, password, pin });
    }
  }
  const isolated = runtime({ [moduleKey('core/api/Transport')]: { Transport, SessionIdentity } });
  const { ProtocolClient } = isolated.load('core/api/ProtocolClient');
  let version = 0,
    waiting = deferred();
  const vault = { version: () => version, material: async () => waiting.promise };
  const client = new ProtocolClient(vault),
    material = { archive: new Uint8Array([1]), password: 'p', wipe: () => {} };
  const pending = client.connect('https://gateway.example', null);
  client.releaseAll();
  waiting.resolve(material);
  await assert.rejects(pending);
  await t.test('releaseAll fences a connection that is still opening', () =>
    assert.equal(Transport.instance.sessions.size, 0)
  );
  waiting = deferred();
  const fresh = client.connect('https://gateway.example', null);
  waiting.resolve(material);
  await fresh;
  version++;
  waiting = deferred();
  const replacement = client.connect('https://gateway.example', null);
  waiting.resolve({ ...material, password: 'new' });
  await replacement;
  await t.test('same pin with a renewed identity opens a fresh transport', () =>
    assert.equal(Transport.instance.sessions.get('https://gateway.example').password, 'new')
  );
  client.releaseAll();
  const firstMaterial = deferred(),
    secondMaterial = deferred();
  let reads = 0,
    wipes = 0;
  const concurrent = new ProtocolClient({
    version: () => 0,
    material: () => (++reads === 1 ? firstMaterial.promise : secondMaterial.promise),
  });
  const first = concurrent.connect('https://gateway.example', null),
    second = concurrent.connect('https://gateway.example', null);
  firstMaterial.resolve({ ...material, wipe: () => wipes++ });
  await first;
  const session = Transport.instance.sessions.get('https://gateway.example');
  secondMaterial.resolve({ ...material, wipe: () => wipes++ });
  await second;
  await t.test('concurrent connects preserve the live session and wipe both credential copies', () => {
    assert.equal(Transport.instance.liveClosures, 0);
    assert.equal(Transport.instance.sessions.get('https://gateway.example'), session);
    assert.equal(wipes, 2);
  });
});

test('Reading saved invitations and node paths after a restart', async (t) => {
  const files = new Map();
  const atomic = {
    read: (f) => files.get(f) ?? null,
    readText: (f) => files.get(f) ?? null,
    writeAtomic: (f, s) => files.set(f, s),
    removeWithTemporary: (f) => files.delete(f),
    ensureDirectory: () => {},
    originKey: (s) => Buffer.from(s).toString('hex'),
  };
  const isolated = runtime({ [moduleKey('core/store/AtomicFile')]: { AtomicFile: atomic } });
  const { StagedSetup, StagedSetupStore } = isolated.load('core/pairing/StagedSetup');
  const vault = { forget: async () => {}, presence: async () => 'present' };
  const store = new StagedSetupStore(vault);
  const a = new StagedSetup(
    'https://a.example',
    'a'.repeat(64),
    'A',
    'Phone',
    'f'.repeat(64),
    'ref',
    Date.now() + 600000,
    null
  );
  const b = new StagedSetup(
    'https://b.example',
    'b'.repeat(64),
    'B',
    'Phone',
    'e'.repeat(64),
    'ref2',
    Date.now() + 600000,
    null
  );
  store.stage(a);
  store.stage(b);
  const restarted = new StagedSetupStore(vault);
  await t.test('only the newest pending gateway survives a store restart', () =>
    assert.equal(restarted.readAll().length, 1)
  );
  await restarted.discard(a.origin);
  await t.test('abandoning one gateway leaves the other pending', () =>
    assert.equal(restarted.readAll()[0].origin, b.origin)
  );
  const { NodeCacheStore } = isolated.load('core/store/NodeCacheStore');
  const cache = new NodeCacheStore();
  const M = isolated.load('core/model/Models');
  const road = new M.GatewayPath('https://other.example', 'ref', true, 1, false, null);
  const tunnel = new M.GatewayPath(a.origin, 'ref', true, 1, true, null, M.LinkKind.Tunnel);
  cache.write(a.origin, [new M.Node(a.node, 'A', [tunnel, road])], Date.now());
  await t.test('node cache stores one origin and retains declared tunnel links', () => {
    const loaded = cache.read(a.origin, 'ref');
    assert(loaded);
    assert.equal(loaded.nodes[0].paths.length, 1);
    assert.equal(loaded.nodes[0].paths[0].link, M.LinkKind.Tunnel);
  });
});
