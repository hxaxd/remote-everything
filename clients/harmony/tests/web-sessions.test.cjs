const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runtime, moduleKey, deferred } = require('./arkts-runtime.cjs');

for (const failClear of [false, true]) {
  test(
    failClear ? 'Block the next session after cleanup fails' : 'Switch apps without carrying over private storage',
    async (t) => {
      const calls = [],
        files = new Map();
      let cookies = [];
      const atomic = {
        exists: (f) => files.has(f),
        readBytes: (f) => files.get(f),
        ensureDirectory: () => {},
        writeBytesAtomic: (f, b) => files.set(f, b.slice()),
      };
      class HuksVault {
        async seal(alias, scope, password, data) {
          calls.push('save');
          return data.slice();
        }
        async unseal(alias, scope, data) {
          return { archive: data.slice(), wipe: () => {} };
        }
      }
      const webview = {
        WebDestroyMode: { FAST_MODE: 1 },
        WebviewController: { setWebDestroyMode: () => {} },
        WebHttpCookieSameSitePolicy: { NONE: 0, LAX: 1, STRICT: 2 },
        WebCookieManager: {
          clearAllCookies: async () => {},
          clearAllCookiesSync: () => {
            calls.push('clear-cookies');
            cookies = [];
          },
          existCookie: () => cookies.length > 0,
          fetchAllCookies: async () => {
            calls.push('snapshot');
            return cookies;
          },
          configCookie: async (url, header) => {
            cookies = [{ name: 'session', value: header.split(';')[0].split('=')[1] }];
          },
        },
        WebStorage: {
          deleteAllData: (privateMode) => {
            assert.equal(privateMode, true);
            calls.push('clear-storage');
            if (failClear) throw new Error('storage failure');
          },
        },
      };
      const isolated = runtime(
        {
          [moduleKey('core/store/AtomicFile')]: { AtomicFile: atomic },
          [moduleKey('core/identity/HuksVault')]: { HuksVault },
          [moduleKey('app/web/WebDownloads')]: {
            WebDownloads: {
              allowSession: () => calls.push('open'),
              stopSession: () => calls.push('stop-downloads'),
            },
          },
        },
        {
          '@kit.ArkWeb': { webview },
          '@kit.ArkTS': {
            util: {
              TextDecoder: class {
                decodeToString(bytes) {
                  return Buffer.from(bytes).toString();
                }
              },
            },
          },
        }
      );
      const { WebSessions } = isolated.load('app/web/WebSessions');
      const url = 'https://gateway.example/',
        scope = await WebSessions.enter(url, 'node/a', url);
      cookies = [
        {
          name: 'session',
          value: 'a',
          domain: 'gateway.example',
          path: '/',
          isSessionCookie: true,
          expiresDate: '',
          isSecure: true,
          isHttpOnly: true,
          samesitePolicy: 1,
        },
      ];
      calls.length = 0;
      const detached = deferred(),
        freezing = deferred();
      const leaving = WebSessions.leave(
        scope,
        url,
        async () => {
          calls.push('detach');
          freezing.resolve();
          await detached.promise;
        },
        async () => calls.push('destroy')
      );
      await freezing.promise;
      const opening = WebSessions.enter(url, 'node/b', url);
      const refused = failClear ? assert.rejects(opening) : null;
      assert.deepEqual(calls, ['stop-downloads', 'detach']);
      detached.resolve();
      if (failClear) {
        await assert.rejects(leaving);
        await refused;
        await assert.rejects(WebSessions.enter(url, 'node/a', url));
        await t.test('private storage cleanup failure blocks all later web sessions', () =>
          assert.equal(calls.includes('open'), false)
        );
      } else {
        await leaving;
        const second = await opening;
        await t.test('web switch detaches before snapshot and clears private storage before the next app', () => {
          assert.deepEqual(calls.slice(0, 7), [
            'stop-downloads',
            'detach',
            'snapshot',
            'save',
            'destroy',
            'clear-storage',
            'clear-cookies',
          ]);
          assert.equal(cookies.length, 0);
          assert.equal(calls.at(-1), 'open');
        });
        await WebSessions.leave(
          second,
          url,
          async () => {},
          async () => {}
        );
      }
    }
  );
}
