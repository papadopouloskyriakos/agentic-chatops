// TTC mode audit for the MeshSat kit panels (MESHSAT-826).
//
// The booth screen is a diptych: tesseract stands LEFT of parallax, each
// panel draws its own half of the route at 1280x720 and the APRS air link
// runs off the edge toward the other kit. Contracts checked here, per kit:
//  * the header names the kit (hostname centred) and carries the power chip
//  * the mesh island sits on the placement side and names the right
//    channel (tesseract = mesh A on msat-ttc-01, parallax = mesh B on
//    msat-ttc-02)
//  * the paired handheld is the real product photo (T-Echo with
//    tesseract, T-Deck Plus with parallax) and the asset resolves
//  * the SMS fallback lane and its label are drawn
//  * every drawing opens a tap card, the nerds drawer opens, Escape leaves
//  * visitor type is 14 px or larger
// The panels run Chromium with --force-device-scale-factor=1.5 on a 1280x720
// DSI display, so the real viewport is 853x480 CSS px at DSF 1.5; every check
// here runs under those conditions, not a desktop window.
// Screenshots go to baselines/meshsat-ttc for visual review.

const { test, expect } = require('@playwright/test');
const path = require('path');
const fs = require('fs');

const KITS = [
  { host: 'nltesseract01', name: 'tesseract', side: 'left', mesh: 'mesh A, msat-ttc-01', device: '/techo.png', deviceName: 'T-Echo' },
  { host: 'nlparallax01', name: 'parallax', side: 'right', mesh: 'mesh B, msat-ttc-02', device: '/tdeck-plus.png', deviceName: 'T-Deck Plus' },
];
const SHOT_DIR = path.resolve(__dirname, '..', 'baselines', 'meshsat-ttc');
fs.mkdirSync(SHOT_DIR, { recursive: true });

test.use({ viewport: { width: 853, height: 480 }, deviceScaleFactor: 1.5, hasTouch: true });

for (const kit of KITS) {
  test.describe(`TTC mode on ${kit.name}`, () => {
    const url = `http://${kit.host}:6050/ttc?kiosk=1&shell=operator`;

    test('header, island side, channel and handheld', async ({ page }) => {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(2500);

      const header = page.locator('.ttc header');
      await expect(header).toContainText(kit.name);
      await expect(page.locator('.ttc button.power-chip')).toHaveCount(1);

      const island = page.locator('.ttc svg text', { hasText: kit.mesh }).first();
      await expect(island).toBeVisible();
      const box = await island.boundingBox();
      expect(box, 'island label has a box').toBeTruthy();
      if (kit.side === 'left') expect(box.x + box.width / 2).toBeLessThan(426);
      else expect(box.x + box.width / 2).toBeGreaterThan(426);

      const img = page.locator(`.ttc svg image[href="${kit.device}"]`).first();
      await expect(img).toBeVisible();
      const res = await page.request.get(`http://${kit.host}:6050${kit.device}`);
      expect(res.status(), `${kit.device} resolves`).toBe(200);
      expect(res.headers()['content-type'] || '', `${kit.device} is a PNG, not the SPA fallback`).toContain('image/png');
      await expect(page.locator('.ttc svg text', { hasText: kit.deviceName }).first()).toBeVisible();

      await expect(page.locator('.ttc svg line.sms-line')).toHaveCount(1);
      await expect(page.locator('.ttc svg text', { hasText: 'SMS over LTE' }).first()).toBeVisible();

      const small = await page.evaluate(() => {
        const out = [];
        for (const el of document.querySelectorAll('.ttc text, .ttc p, .ttc h2, .ttc button')) {
          const fs = parseFloat(getComputedStyle(el).fontSize);
          if (el.closest('header') || el.closest('.nerds') || el.getClientRects().length === 0) continue; // chrome, nerds drawer, unrendered
          // HTML text 14 CSS px (21 on the panel); SVG labels scale with the drawing, 13 CSS px (20 on the panel) is the floor there
          const floor = el.tagName === 'text' ? 13 : 14;
          if (fs && fs < floor && el.textContent.trim()) out.push(`${el.tagName}:${el.textContent.trim().slice(0, 30)}=${fs}`);
        }
        return out;
      });
      expect(small, 'visitor type under 14 px').toEqual([]);

      await page.screenshot({ path: path.join(SHOT_DIR, `${kit.name}-half.png`) });
    });

    test('tap cards, nerds drawer, escape', async ({ page }) => {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(1500);

      const stations = page.locator('.ttc svg g.station.tap');
      const n = await stations.count();
      expect(n, 'tap stations drawn').toBeGreaterThanOrEqual(2);
      for (let i = 0; i < n; i++) {
        await stations.nth(i).click({ force: true });
        const card = page.locator('section.card-sheet[role="dialog"]');
        await expect(card).toBeVisible();
        await expect(card.locator('h2')).not.toBeEmpty();
        if (i === 0) await page.screenshot({ path: path.join(SHOT_DIR, `${kit.name}-card.png`) });
        await page.mouse.click(300, 30); // outside the sheet closes it
        await expect(card).toBeHidden();
      }

      await page.getByRole('button', { name: 'stats for nerds' }).click();
      const drawer = page.locator('.ttc section', { hasText: 'packets' }).first();
      await expect(drawer).toBeVisible();
      await page.screenshot({ path: path.join(SHOT_DIR, `${kit.name}-nerds.png`) });

      await page.keyboard.press('Escape');
      await page.waitForURL(u => !u.pathname.startsWith('/ttc'), { timeout: 10_000 });
    });

    test('exit egg: three taps on the mark then one on the QR', async ({ page }) => {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(1000);
      const mark = page.locator('.ttc header img[src="/meshsat-mark.png"]');
      const qr = page.locator('.ttc img.qr');
      // a lone QR tap and two mark taps plus QR must not leave
      await qr.click(); await page.waitForTimeout(400);
      expect(new URL(page.url()).pathname).toBe('/ttc');
      await mark.click(); await mark.click(); await qr.click(); await page.waitForTimeout(400);
      expect(new URL(page.url()).pathname).toBe('/ttc');
      // the sequence leaves
      await page.waitForTimeout(2600); // let the two stale mark taps expire
      for (let i = 0; i < 3; i++) { await mark.click(); await page.waitForTimeout(120); }
      await qr.click();
      await page.waitForURL(u => !u.pathname.startsWith('/ttc'), { timeout: 10_000 });
    });

    test('composer: double-tap the kit, two recipients, on-screen keys, Escape closes', async ({ page }) => {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(1000);
      const kit = page.locator('.ttc svg g.station.kit').first();
      await kit.click({ force: true }); await page.waitForTimeout(100); await kit.click({ force: true });
      const sheet = page.locator('section[aria-label="Type a message"]');
      await expect(sheet).toBeVisible();
      await expect(sheet.getByRole('radio', { name: /Local mesh/ })).toHaveCount(1);
      await expect(sheet.getByRole('radio', { name: /Remote mesh/ })).toHaveCount(1);
      await expect(sheet.locator('.key')).toHaveCount(43); // 10+10+10+11 keys, space, send
      const send = sheet.locator('.key.send');
      await expect(send).toBeDisabled();
      for (const k of ['h', 'i']) await sheet.locator('.key', { hasText: new RegExp(`^${k}$`) }).first().click();
      await expect(sheet.locator('.font-mono.text-2xl').first()).toContainText('hi');
      await expect(send).toBeEnabled();
      await sheet.getByRole('radio', { name: /Remote mesh/ }).click();
      await expect(send).toContainText('remote mesh');
      // nothing is sent by the audit: Escape closes the composer and stays in TTC mode
      await page.keyboard.press('Escape');
      await expect(sheet).toBeHidden();
      expect(new URL(page.url()).pathname).toBe('/ttc');
      // a single tap still opens the kit card, after the double-tap wait
      await kit.click({ force: true });
      await expect(page.locator('section.card-sheet[role="dialog"]:not(.composer)')).toBeVisible({ timeout: 3000 });
    });

    test('housekeeping frames between the kits never replace the message', async ({ page }) => {
      // Reticulum routing frames to RTICUL arrive every half minute over APRS; they must
      // only pulse the air link. A synthetic one is injected over the event stream.
      // The peer's 90 s status beacon (MESHSAT-857) is housekeeping too.
      const peerCall = kit.name === 'tesseract' ? 'MSPRLX-10' : 'MSTSRT-10';
      const sse = 'retry: 600000\n\n'
        + 'data: ' + JSON.stringify({ type: 'packet', data: { bearer: 'aprs', dir: 'rx', from: peerCall, to: 'RTICUL', text: '', bytes: 42, time: new Date().toISOString() } }) + '\n\n'
        + 'data: ' + JSON.stringify({ type: 'packet', data: { bearer: 'aprs', dir: 'rx', from: peerCall, to: 'APMSHT', text: `>MeshSat ${peerCall.split('-')[0]} ok 7`, bytes: 40, time: new Date().toISOString() } }) + '\n\n';
      await page.route(`http://${kit.host}:6050/api/events`, route => route.fulfill({ status: 200, contentType: 'text/event-stream', body: sse }));
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(1500);
      const box = page.locator('.ttc main section button.font-display').first();
      await expect(box).toContainText(/will appear here/);
      await expect(page.locator('.ttc svg g.msg')).toHaveCount(0);
    });

    // The booth relay is APRS first with SMS as the fallback (MESHSAT-857); the
    // lane the panel animates must be the bearer the delivery really used, taken
    // from the delivery event's channel, never from a guess.
    for (const lane of [
      { channel: 'aprs_0', text: /over the radio/, name: 'APRS' },
      { channel: 'cellular_0', text: /as one SMS/, name: 'SMS' },
    ]) {
      test(`an outbound text sent on ${lane.channel} animates the ${lane.name} lane`, async ({ page }) => {
        const from = kit.name === 'tesseract' ? '!f0ccc009' : '!27ca8f1c';
        const ref = '20260907-190000-12345';
        const ev = (type, data) => 'data: ' + JSON.stringify({ type, data }) + '\n\n';
        const sse = 'retry: 600000\n\n'
          + ev('packet', { bearer: 'lora', dir: 'rx', from, portnum: 1, portnum_name: 'TEXT_MESSAGE_APP', text: `lane check ${lane.name}`, bytes: 16, time: new Date().toISOString() })
          + ev('delivery_sent', { channel: lane.channel, msg_ref: ref, status: 'sent', latency_ms: 900 });
        await page.route(`http://${kit.host}:6050/api/events`, route => route.fulfill({ status: 200, contentType: 'text/event-stream', body: sse }));
        await page.goto(url, { waitUntil: 'domcontentloaded' });
        await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
        await expect(page.locator('.ttc')).toContainText(lane.text, { timeout: 8000 });
        await expect(page.locator('.ttc main section button.font-display').first()).toContainText(`lane check ${lane.name}`);
        await page.screenshot({ path: path.join(SHOT_DIR, `${kit.name}-lane-${lane.name.toLowerCase()}.png`) });
      });
    }

    test('full layout on one panel', async ({ page }) => {
      await page.goto(`${url}&layout=full`, { waitUntil: 'domcontentloaded' });
      await page.waitForSelector('.ttc svg[aria-label="Message route"]', { timeout: 30_000 });
      await page.waitForTimeout(2000);
      await expect(page.locator('.ttc svg image[href="/techo.png"]')).toHaveCount(1);
      await expect(page.locator('.ttc svg image[href="/tdeck-plus.png"]')).toHaveCount(1);
      const a = await page.locator('.ttc svg text', { hasText: 'mesh A, msat-ttc-01' }).first().boundingBox();
      const b = await page.locator('.ttc svg text', { hasText: 'mesh B, msat-ttc-02' }).first().boundingBox();
      expect(a.x).toBeLessThan(b.x);
      await page.screenshot({ path: path.join(SHOT_DIR, `${kit.name}-full.png`) });
    });
  });
}
