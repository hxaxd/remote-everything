const path = require('node:path');
const { spawnSync } = require('node:child_process');

const cwd = path.resolve(__dirname, '../../..');
const env = {
  ...process.env,
  BROWSER_CHANNEL: process.env.BROWSER_CHANNEL || 'chromium',
  PLAYWRIGHT_MODULE: require.resolve('playwright'),
};

function run(command, ...args) {
  const result = spawnSync(command, args, { cwd, env, stdio: 'inherit' });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status || 1);
}

run(process.execPath, '--test', '--test-timeout=30000', 'clients/harmony/tests/*.test.cjs');
run(process.execPath, 'internal/client/webclient/tests/browser.cjs');
run(process.execPath, 'clients/behavior/tests/web-capabilities.cjs');
run(process.execPath, 'clients/behavior/tests/web-first-paint.cjs');
run('go', 'test', '-count=1', '-run', '^TestBrowserLoading$', './internal/client/webclient');
