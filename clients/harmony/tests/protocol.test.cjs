const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { runtime } = require('./arkts-runtime.cjs');

const r = runtime(),
  M = r.load('core/model/Models'),
  D = r.load('core/api/Dto');
test('every message the client exposes has exactly one shared key', () => {
  const { MessageKeys } = r.load('core/model/MessageKeys');
  const expected = JSON.parse(
    fs.readFileSync(path.resolve(__dirname, '../../behavior/fixtures/message-keys.json'), 'utf8')
  );
  const actual = Object.values(MessageKeys).filter((value) => typeof value === 'string');
  assert.deepEqual(actual.sort(), expected.sort());
});
const Merge = r.load('core/api/Merge'),
  { PathSelector } = r.load('core/pathselect/PathSelector');
const paths = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../../behavior/fixtures/paths.json'), 'utf8'));
const tls = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../../behavior/fixtures/tls.json'), 'utf8'));
const pinning = r.load('core/api/Pinning');
test('shared TLS hostname expiry and mismatched-pin counterexamples', () => {
  for (const entry of tls.cases) {
    const pin = new M.ServerPin(
      entry.mismatch ? '0'.repeat(64) : tls.pin.fingerprint,
      entry.mismatch ? 'A'.repeat(43) + '=' : tls.pin.publicKeyPin
    );
    assert.equal(
      pinning.certificateMatchesPin(
        new Uint8Array(Buffer.from(tls.certificates[entry.certificate], 'base64')),
        pin,
        entry.host
      ),
      entry.trusted,
      entry.host
    );
  }
});
test('shared private address cases', () => {
  for (const c of paths.privateHosts) assert.equal(Merge.isPrivateHost(c.host), c.private, c.host);
});
test('shared declaration fallback and restoration action chain', () => {
  for (const chain of paths.updates) {
    const selector = new PathSelector();
    for (const step of chain.steps) {
      const node = new M.Node(
        'node',
        chain.name,
        step.paths.map(
          (p) => new M.GatewayPath(p.origin, p.origin, p.reachable, p.latencyMs, p.isPrivate, null, p.link)
        )
      );
      const chosen = selector.choose(node);
      assert.equal(chosen?.origin, step.chosen);
      assert.equal(chosen?.link, step.link);
      selector.remember([node]);
    }
  }
});
const wire = JSON.parse(
  fs.readFileSync(path.resolve(__dirname, '../../behavior/fixtures/wire-cases.json'), 'utf8')
);
const setup = r.load('core/setup/SetupUri'),
  release = r.load('core/update/UpdateChecker');
const decode = {
  nodes: D.decodeNodes,
  apps: D.decodeCatalog,
  catalog: D.decodeCatalog,
  control: D.decodeControl,
  pair: D.decodePairing,
  pairing: D.decodePairing,
  error: (body) => {
    if (D.failureCode(body) === null) throw new Error('invalid refusal');
  },
  release: release.decodeRelease,
  setup: (body) => setup.parseSetupUri(JSON.parse(body).uri),
  activation: (body) => {
    try {
      const c = D.decodeCatalog(body);
      r.load('core/api/Wire').validateActivation(c.computerConnected, c.code);
    } catch (error) {
      if (D.failureCode(body) === null) throw error;
    }
  },
};
test('shared strict wire cases', () => {
  for (const c of wire.cases) {
    assert(decode[c.kind], c.kind);
    let accepted = true;
    try {
      decode[c.kind](JSON.stringify(c.payload));
    } catch {
      accepted = false;
    }
    assert.equal(accepted, c.expect === 'accept', c.name);
  }
});
