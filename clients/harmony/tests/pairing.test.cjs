const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runtime, moduleKey, deferred, flush } = require('./arkts-runtime.cjs');

test('Manual retries while approval is pending', async (t) => {
  const isolated = runtime();
  const { PairingSession } = isolated.load('app/PairingSession');
  const { PairingResult } = isolated.load('core/pairing/PairingService');
  const staged = {
    origin: 'https://approval.example',
    node: 'a'.repeat(64),
    nodeName: 'Desk',
    deviceName: 'Phone',
    serverPin: null,
  };
  const records = [staged],
    entered = deferred(),
    reply = deferred();
  let calls = 0;
  const service = {
    pair: async () => PairingResult.waiting(null),
    resume: async () => {
      calls++;
      if (calls === 1) {
        entered.resolve();
        await reply.promise;
      }
      return PairingResult.waiting(null);
    },
  };
  const session = new PairingSession(
    service,
    { readAll: () => records },
    { reloadIdentities: () => {}, identitiesSnapshot: () => [], refreshNodes: async () => {} }
  );
  session.beginApprovalPolling();
  const first = isolated.next();
  await entered.promise;
  session.beginApprovalPolling();
  await session.retryStaged(staged.origin);
  await t.test('approval retry cannot duplicate an in-flight request or timer', () => {
    assert.equal(calls, 1);
    assert.equal(isolated.timers.size, 0);
    assert.deepEqual(Array.from(session.checkingOrigins), [staged.origin]);
  });
  session.varForeground = false;
  session.stopApprovalPolling();
  reply.resolve();
  await first;
  await t.test('late approval reply cannot restart polling in the background', () => {
    assert.equal(isolated.timers.size, 0);
    assert.equal(session.checkingOrigins.length, 0);
    assert.equal(session.pendingSetups.length, 1);
  });
  session.varForeground = true;
  const retry = session.retryStaged(staged.origin);
  await flush();
  await t.test('fast approval replies keep feedback visible for the shared minimum', () => {
    assert.deepEqual(Array.from(session.checkingOrigins), [staged.origin]);
    assert.equal(isolated.timers.size, 1);
    assert.equal(isolated.load('core/model/Cadence').Cadence.approvalFeedbackMinMs, 1500);
  });
  await session.retryStaged(staged.origin);
  await t.test('repeated retry during feedback does not send another request', () => assert.equal(calls, 2));
  await isolated.next();
  await retry;
  for (let tick = 0; tick < 125; tick++) {
    const poll = isolated.next();
    await flush();
    await isolated.next();
    await poll;
  }
  await t.test('approval checks continue automatically beyond ten minutes', () => {
    assert.equal(session.pendingSetups.length, 1);
    assert.equal(session.checkingOrigins.length, 0);
    assert.equal(isolated.timers.size, 1);
  });
  records.length = 0;
  await isolated.next();
  await t.test('approval checks end when no pending records remain', () => assert.equal(isolated.timers.size, 0));
  session.stopApprovalPolling();
});

test('Approval feedback while the app changes screens', async (t) => {
  const isolated = runtime(),
    { PairingSession } = isolated.load('app/PairingSession'),
    { PairingResult } = isolated.load('core/pairing/PairingService');
  const staged = {
    origin: 'https://feedback.example',
    node: 'b'.repeat(64),
    nodeName: 'Desk',
    deviceName: 'Phone',
    serverPin: null,
  };
  const records = [staged],
    reply = deferred();
  const session = new PairingSession(
    {
      resume: async () => {
        await reply.promise;
        return PairingResult.waiting(null);
      },
    },
    { readAll: () => records },
    { reloadIdentities: () => {}, identitiesSnapshot: () => [], refreshNodes: async () => {} }
  );
  const slow = session.retryStaged(staged.origin);
  isolated.elapse(2000);
  reply.resolve();
  await slow;
  await t.test('slow approval checks do not add another minimum delay', () => {
    assert.equal(session.checkingOrigins.length, 0);
    assert.equal(isolated.timers.size, 1);
  });
  session.stopApprovalPolling();
  let finished = false;
  const approved = new PairingSession(
    {
      resume: async () => {
        records.length = 0;
        return PairingResult.activated();
      },
    },
    { readAll: () => records },
    { reloadIdentities: () => {}, identitiesSnapshot: () => [], refreshNodes: async () => {} }
  );
  approved.onFinished = () => {
    finished = true;
  };
  const success = approved.retryStaged(staged.origin);
  await flush();
  await t.test('approval navigation is immediate while minimum feedback completes', () =>
    assert.equal(finished, true)
  );
  await isolated.next();
  await success;
});

test('Cancelling, replacing and finishing a pairing request', async (t) => {
  const files = new Map(),
    atomic = {
      readText: (f) => files.get(f) ?? null,
      writeAtomic: (f, s) => files.set(f, s),
      removeWithTemporary: (f) => files.delete(f),
      ensureDirectory: () => {},
      originKey: (s) => Buffer.from(s).toString('hex'),
    };
  const isolated = runtime({ [moduleKey('core/store/AtomicFile')]: { AtomicFile: atomic } });
  const { PairingService, PairingVerdict } = isolated.load('core/pairing/PairingService');
  const { StagedSetupStore } = isolated.load('core/pairing/StagedSetup');
  const credentials = new Map([
      ['https://a.example', 'live-A'],
      ['https://b.example', 'live-B'],
    ]),
    active = new Map();
  const originals = [
    { origin: 'https://a.example', credentialRef: 'uri-live-A', certificateFingerprint: 'a'.repeat(64) },
    { origin: 'https://b.example', credentialRef: 'uri-live-B', certificateFingerprint: 'b'.repeat(64) },
  ];
  let identities = originals.slice(),
    admitted = false,
    heldNode = '',
    hold = null,
    connectRefs = [];
  const vault = {
    version: () => 0,
    adopt: async (key) => {
      credentials.set(key, 'new');
      return { fingerprint: 'f'.repeat(64), keyUri: 'uri-' + key };
    },
    forget: async (key) => {
      credentials.delete(key);
    },
    webIdentity: async (key) => 'uri-' + key,
    promote: (origin, key) => {
      const old = active.get(origin) ?? origin;
      active.set(origin, key);
      return old;
    },
    retire: async (key) => credentials.delete(key),
  };
  const transaction = new StagedSetupStore(vault);
  const client = {
    releaseAll: () => {},
    release: () => {},
    pair: async () => ({
      credentialPkcs12: 'data',
      certificateFingerprint: 'f'.repeat(64),
      deviceName: 'Phone',
      pendingExpiresAt: '2099-01-01T00:00:00Z',
    }),
    connect: async (origin, pin, ref) => {
      connectRefs.push(ref);
      assert(credentials.has(ref));
    },
    activate: async (origin, node) => {
      if (node === heldNode && hold) {
        await hold.promise;
        return { pending: false, failure: null };
      }
      return { pending: !admitted, failure: null };
    },
  };
  const service = new PairingService(client, vault, transaction, {
    readIdentities: () => identities,
    writeIdentities: (value) => {
      identities = value;
    },
  });
  const invite = (origin, node, invitation) => ({ origin, node, nodeName: 'Desk', invitation, serverPin: null });
  const a = invite('https://a.example', 'a'.repeat(64), 'first'),
    b = invite('https://b.example', 'b'.repeat(64), 'second');
  await service.pair(a, 'Phone');
  const first = transaction.read();
  await t.test('pending replacement keeps existing credentials and identities untouched', () => {
    assert.equal(credentials.get(a.origin), 'live-A');
    assert.equal(credentials.get(b.origin), 'live-B');
    assert.deepEqual(identities, originals);
    assert.notEqual(first.credentialRef, a.origin);
  });
  service.cancelPending();
  await flush();
  await t.test('cancelling pairing deletes only its temporary credential', () => {
    assert(!credentials.has(first.credentialRef));
    assert.equal(credentials.get(a.origin), 'live-A');
    assert.equal(credentials.get(b.origin), 'live-B');
    assert.deepEqual(identities, originals);
  });
  await service.pair(a, 'Phone');
  const replaced = transaction.read();
  await service.pair(b, 'Phone');
  await t.test('a new gateway request replaces the sole pending request', () => {
    assert.equal(transaction.readAll().length, 1);
    assert.equal(transaction.read().origin, b.origin);
    assert(!credentials.has(replaced.credentialRef));
    assert.deepEqual(identities, originals);
  });
  heldNode = b.node;
  hold = deferred();
  const late = service.resume(transaction.read(), null);
  await flush();
  await service.pair({ ...a, invitation: 'third' }, 'Phone');
  const newest = transaction.read();
  hold.resolve();
  await late;
  await t.test('late approval of a superseded request cannot promote or replace the newest request', () => {
    assert.equal(transaction.read().credentialRef, newest.credentialRef);
    assert.deepEqual(identities, originals);
    assert.equal(active.size, 0);
  });
  admitted = true;
  heldNode = '';
  await service.resume(newest, null);
  await flush();
  await t.test('approved replacement retires only its previous gateway credential', () => {
    assert.equal(transaction.read(), null);
    assert.equal(active.get(a.origin), newest.credentialRef);
    assert(!credentials.has(a.origin));
    assert.equal(credentials.get(b.origin), 'live-B');
    assert.equal(
      identities.find((i) => i.origin === b.origin),
      originals[1]
    );
    assert.equal(identities.find((i) => i.origin === a.origin).credentialRef, 'uri-' + newest.credentialRef);
  });
});

test('Temporary and final refusals while activating', async (t) => {
  const isolated = runtime(),
    M = isolated.load('core/model/Errors');
  const { PairingService, PairingVerdict } = isolated.load('core/pairing/PairingService');
  for (const code of [M.ErrorCode.NotFound, M.ErrorCode.Unauthorized]) {
    let current = {
      origin: 'https://approval.example',
      node: 'a'.repeat(64),
      nodeName: 'Desk',
      serverPin: null,
      expired: false,
      certificateFingerprint: 'f'.repeat(64),
    };
    const staged = current;
    const service = new PairingService(
      {
        connect: async () => {},
        release: () => {},
        activate: async () => ({ pending: false, failure: new M.ClientError(code, 404) }),
      },
      {},
      {
        read: () => current,
        discard: async () => {
          current = null;
        },
      },
      {}
    );
    const result = await service.resume(staged, null);
    await t.test(
      code === M.ErrorCode.NotFound
        ? 'temporary node absence retains approval and automatic retry'
        : 'final activation refusal ends the pending request',
      () => {
        assert.equal(
          result.verdict,
          code === M.ErrorCode.NotFound ? PairingVerdict.WaitingApproval : PairingVerdict.Failed
        );
        assert.equal(current !== null, code === M.ErrorCode.NotFound);
      }
    );
  }
});
