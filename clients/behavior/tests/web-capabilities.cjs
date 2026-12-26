const { chromium, webkit } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const fs = require('node:fs/promises');
const path = require('node:path');
const http = require('node:http');
const assert = require('node:assert/strict');

async function returnFromPopup(page) {
  const popupEvent = page.waitForEvent('popup');
  await page.locator('#popup').click();
  const popup = await popupEvent;
  const closed = popup.waitForEvent('close');
  await Promise.race([closed, popup.locator('#finish').click()]);
  await closed;
  await page.waitForFunction(() =>
    document.querySelector('#result').textContent.includes('popup-result: complete')
  );
}

async function readStoredDataAfterReload(page) {
  await page.locator('#store').click();
  await page.waitForFunction(() => document.querySelector('#result').textContent.includes('store:'));
  const value = await page.evaluate(() => localStorage.getItem('fixture'));
  assert(value);
  await page.reload();
  await page.locator('#read').click();
  await page.waitForFunction(() => document.querySelector('#result').textContent.includes('\nread: '));
  const output = await page.locator('#result').textContent();
  const stored = JSON.parse(output.split('\nread: ')[1]);
  assert.equal(stored.localStorage, value);
  assert.equal(stored.indexedDB, value);
}

async function uploadMultipleFiles(page) {
  await page.locator('#multiple').setInputFiles([
    { name: 'fixture.txt', mimeType: 'text/plain', buffer: Buffer.from('fixture') },
    {
      name: 'fixture.png',
      mimeType: 'image/png',
      buffer: Buffer.from(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZVLkAAAAASUVORK5CYII=',
        'base64'
      ),
    },
  ]);
  const result = await page.locator('#result').textContent();
  assert(result.includes('fixture.txt') && result.includes('fixture.png'));
}

async function downloadBlob(page) {
  const event = page.waitForEvent('download');
  await page.locator('#download').click();
  const download = await event;
  assert.equal(download.suggestedFilename(), 'client-capability.txt');
  assert.equal(await fs.readFile(await download.path(), 'utf8'), 'client capability fixture\n');
}

async function main() {
  const fixture = await fs.readFile(path.resolve(__dirname, '../web-capabilities.html'));
  const server = http.createServer((request, response) => {
    response.setHeader('Content-Type', 'text/html; charset=utf-8');
    response.end(fixture);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    for (const engine of [chromium, webkit]) {
      const browser = await engine.launch(engine === chromium ? { channel: process.env.BROWSER_CHANNEL } : {});
      try {
        const page = await browser.newPage({ acceptDownloads: true });
        const errors = [];
        page.on('pageerror', (error) => errors.push(error.message));
        await page.goto(`http://127.0.0.1:${server.address().port}/web-capabilities.html`);
        await returnFromPopup(page);
        await readStoredDataAfterReload(page);
        await uploadMultipleFiles(page);
        await downloadBlob(page);
        assert.deepEqual(errors, []);
        console.log(`PASS ${engine.name()}: popup return, persistent storage, multiple upload and blob download.`);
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
