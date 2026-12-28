import { chromium } from 'playwright-core';
import { portal } from './browser.mjs';
import { cdpEndpoint, ensureChrome } from './chrome.mjs';

try {
  await ensureChrome();
  const browser = await chromium.connectOverCDP(cdpEndpoint, { timeout: 5_000 });
  try {
    const [context] = browser.contexts();
    const existing = context.pages().find(page => new URL(page.url()).origin === portal);
    const page = existing ?? await context.newPage();
    await page.bringToFront();
    if (!existing) await page.goto(portal, { waitUntil: 'domcontentloaded', timeout: 12_000 });
  } finally {
    await browser.close();
  }
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
