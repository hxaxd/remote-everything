const { chromium, webkit } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const fs = require('node:fs/promises');
const path = require('node:path');
const http = require('node:http');
const assert = require('node:assert/strict');

async function checkFirstPaint(browser, origin, platform, script, alreadyPainted) {
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  const bridge = `window.paintSignals = 0;
    window.RemoteEverythingPaint = {painted: () => window.paintSignals++};
    window.webkit = {messageHandlers: {RemoteEverythingPaint: {postMessage: () => window.paintSignals++}}};`;

  // iOS injects at document start. Android waits for the visible commit.
  const atStart = platform === 'iOS' && !alreadyPainted;
  if (atStart) await page.addInitScript({ content: bridge + script });
  await page.goto(origin);
  if (!atStart) await page.evaluate(bridge);
  if (platform === 'Android' && !alreadyPainted) await page.evaluate(script);

  await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  assert.equal(await page.evaluate(() => window.paintSignals), 0, `${platform} revealed a blank page`);
  await page.evaluate(() => {
    document.body.textContent = 'Application content';
  });
  if (alreadyPainted) {
    await page.waitForFunction(() => performance.getEntriesByName('first-contentful-paint').length > 0);
    await page.evaluate(script);
  }
  await page.waitForFunction(() => window.paintSignals > 0);
  assert.equal(await page.evaluate(() => window.paintSignals), 1);
  assert.deepEqual(errors, []);
  await page.close();
}

async function main() {
  const server = http.createServer((request, response) => {
    response.setHeader('Content-Type', 'text/html; charset=utf-8');
    response.end('<!doctype html><html><head><title>First paint</title></head><body></body></html>');
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}/`;
  try {
    for (const [platform, engine, file] of [
      ['Android', chromium, 'android/app/src/main/res/raw/first_paint.js'],
      ['iOS', webkit, 'ios/RemoteEverything/Resources/FirstPaint.js'],
    ]) {
      const script = await fs.readFile(path.resolve(__dirname, '../..', file), 'utf8');
      const browser = await engine.launch(engine === chromium ? { channel: process.env.BROWSER_CHANNEL } : {});
      try {
        await checkFirstPaint(browser, origin, platform, script, false);
        await checkFirstPaint(browser, origin, platform, script, true);
        console.log(`PASS ${platform} in ${engine.name()}: blank, delayed and already painted documents.`);
      } finally {
        await browser.close();
      }
    }
  } finally {
    server.close();
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
