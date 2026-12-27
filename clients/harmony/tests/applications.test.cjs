const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runtime, deferred } = require('./arkts-runtime.cjs');

function catalogFixture() {
  const r = runtime(),
    M = r.load('core/model/Models'),
    D = r.load('core/api/Dto'),
    S = r.load('app/State');
  const { PathSelector } = r.load('core/pathselect/PathSelector');
  const identity = new M.Identity('https://first.example', 'Phone', 'f'.repeat(64), 'ref', null, 1);
  const road = new M.GatewayPath(identity.origin, 'ref', true, 1, false, null);
  const rows = new Map(
    ['A', 'B'].map((id) => [id, new S.NodeRow(new M.Node(id, id, [road]), M.NodeStatus.OnlineTunnel)])
  );
  const app = (id, name = id, code = M.AppState.Ready) =>
    new M.AppInfo(
      id,
      name,
      '',
      '',
      '#123456',
      '',
      code === 'ready' || code === 'starting',
      code === 'ready' || code === 'stopping',
      code
    );
  const catalog = (name) => new D.CatalogResponse(true, true, 'ready', [app('editor', name)]);
  const nodes = {
    nodeRow: (id) => rows.get(id),
    selectorForCatalog: () => new PathSelector(),
    identitiesSnapshot: () => [identity],
    markPath: () => {},
  };
  const { CatalogController } = r.load('app/CatalogController');
  return { r, M, D, app, catalog, nodes, CatalogController };
}

test('Returning to a node ignores its stale app list', async (t) => {
  const { catalog, nodes, CatalogController } = catalogFixture();
  const pending = deferred(),
    entered = deferred();
  let calls = 0;
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async (id) => {
        if (++calls === 1) {
          entered.resolve();
          return pending.promise;
        }
        return catalog('fresh');
      },
    },
    {},
    nodes
  );
  const first = c.loadCatalog('A');
  await entered.promise;
  await c.loadCatalog('B');
  await c.loadCatalog('A');
  pending.resolve(catalog('old'));
  await first;
  await t.test('A to B to A does not revive the old catalog', () => assert.equal(c.catalog.apps[0].name, 'fresh'));
});

test('Refreshing a node ignores the previous response', async (t) => {
  const { catalog, nodes, CatalogController } = catalogFixture();
  const pending = deferred(),
    entered = deferred();
  let calls = 0;
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async () => {
        if (++calls === 1) {
          entered.resolve();
          return pending.promise;
        }
        return catalog('fresh');
      },
    },
    {},
    nodes
  );
  const first = c.loadCatalog('A');
  await entered.promise;
  await c.loadCatalog('A');
  pending.resolve(catalog('old'));
  await first;
  await t.test('older same-visit catalogs cannot replace the latest answer', () =>
    assert.equal(c.catalog.apps[0].name, 'fresh')
  );
});

test('Each app reconciles a lost stop reply independently', async (t) => {
  const { r, M, D, app, nodes, CatalogController } = catalogFixture();
  const commands = [];
  const notices = [];
  const ready = new D.ControlResponse(true, 'status', true, true, true, D.ControlCode.Ready, null, null);
  const stopped = new D.ControlResponse(true, 'status', true, false, false, D.ControlCode.Stopped, null, null);
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async () =>
        new D.CatalogResponse(true, true, 'ready', [
          app('one', 'one', commands.includes('one') ? M.AppState.Stopped : M.AppState.Ready),
          app('two'),
        ]),
      status: async (_, node, id) => (id === 'one' && commands.includes(id) ? stopped : ready),
      stop: async (_, node, id) => {
        commands.push(id);
        throw new Error('reply lost');
      },
    },
    {},
    nodes
  );
  c.onToast = (message) => notices.push(message);
  await c.loadCatalog('A');
  await Promise.all(c.catalog.apps.map((item) => c.controlApp('A', item, false)));
  await t.test('lost stop replies leave both apps pending without a failure notice', () => {
    assert(c.isControlling('one') && c.isControlling('two'));
    assert.deepEqual(notices, []);
  });
  await r.next();
  await t.test('a confirmed stop needs no warning', () => {
    assert(!c.isControlling('one'));
    assert.equal(c.catalog.apps.find((item) => item.id === 'one').code, M.AppState.Stopped);
    assert.deepEqual(notices, []);
  });
  await r.next();
  await t.test('only the app still running reports failure, neither stop is resent', () => {
    assert(!c.isControlling('two'));
    assert.deepEqual(notices, [r.load('core/model/MessageKeys').MessageKeys.ERROR_CONTROL_FAILED]);
    assert.deepEqual(commands.sort(), ['one', 'two']);
  });
});

test('Restarting or stopping an app after a timeout', async (t) => {
  const { r, M, D, app, nodes, CatalogController } = catalogFixture();
  const calls = [];
  const notices = [];
  const starting = app('editor', 'Editor', M.AppState.Starting);
  const status = new D.ControlResponse(true, 'status', true, true, false, D.ControlCode.Starting, starting, null);
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async () => new D.CatalogResponse(true, true, 'ready', [starting]),
      status: async () => status,
      start: async () => {
        calls.push('start');
        throw new Error('reply lost');
      },
      stop: async () => {
        calls.push('stop');
        return status;
      },
    },
    {},
    nodes
  );
  c.onToast = (message) => notices.push(message);
  await c.loadCatalog('A');
  await c.controlApp('A', starting, true);
  await c.controlApp('A', starting, true);
  await t.test('a pending start suppresses duplicate taps', () => assert.deepEqual(calls, ['start']));
  while (r.timers.size) await r.next();
  await c.loadCatalog('A');
  await t.test('an app still starting after timeout has controls again', () => {
    assert.deepEqual(notices, [r.load('core/model/MessageKeys').MessageKeys.ERROR_CONTROL_FAILED]);
    assert.equal(c.catalog.apps[0].code, M.AppState.Starting);
    assert(!c.isControlling('editor'));
  });
  await c.controlApp('A', starting, false);
  await t.test('a pending server start can be stopped after refresh', () =>
    assert.deepEqual(calls, ['start', 'stop'])
  );
  c.stopCatalogRefresh();
});

test('The node cannot persist a start request', async (t) => {
  const { r, M, D, app, nodes, CatalogController } = catalogFixture();
  const notices = [];
  const stopped = app('editor', 'Editor', M.AppState.Stopped);
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async () => new D.CatalogResponse(true, true, 'ready', [stopped]),
      status: async () =>
        new D.ControlResponse(true, 'status', true, false, false, D.ControlCode.Stopped, null, null),
      start: async () =>
        new D.ControlResponse(false, 'start', true, false, false, D.ControlCode.StateUpdateFailed, null, null),
    },
    {},
    nodes
  );
  c.onToast = (message) => notices.push(message);
  await c.loadCatalog('A');
  await c.controlApp('A', stopped, true);
  await t.test('a rejected start is reported immediately as a start failure', () => {
    assert.deepEqual(notices, [r.load('core/model/MessageKeys').MessageKeys.ERROR_CONTROL_FAILED]);
    assert(!c.isControlling('editor'));
  });
});

test('The stop helper fails while the app is already down', async (t) => {
  const { r, D, app, catalog, nodes, CatalogController } = catalogFixture();
  const notices = [];
  const status = new D.ControlResponse(true, 'status', true, false, false, D.ControlCode.Stopped, null, null);
  const c = new CatalogController(
    {
      connect: async () => {},
      apps: async () => catalog('Editor'),
      status: async () => status,
      stop: async () =>
        new D.ControlResponse(
          false,
          'stop',
          true,
          false,
          false,
          D.ControlCode.Stopped,
          null,
          'stop_command_failed'
        ),
    },
    {},
    nodes
  );
  c.onToast = (message) => notices.push(message);
  await c.loadCatalog('A');
  await c.controlApp('A', c.catalog.apps[0], false);
  await r.next();
  await t.test('a failed stop helper is reported even when the app has stopped', () =>
    assert(notices.includes(r.load('core/model/MessageKeys').MessageKeys.ERROR_STOP_FAILED))
  );
});
