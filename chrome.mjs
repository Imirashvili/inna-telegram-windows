import { execFile, spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { mkdir } from 'node:fs/promises';
import { createConnection } from 'node:net';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);
const port = Number(process.env.INNA_CHROME_PORT ?? 9222);
const profileRoot = join(process.env.LOCALAPPDATA, 'InnaTelegram');
const bundledChrome = fileURLToPath(new URL('./runtime/chrome-win64/chrome.exe', import.meta.url));
const stopScript = fileURLToPath(new URL('./chrome.ps1', import.meta.url));
export const cdpEndpoint = `http://127.0.0.1:${port}`;
let recovery;

export async function isChromeReady() {
  try {
    const response = await fetch(`${cdpEndpoint}/json/version`, { redirect: 'error', signal: AbortSignal.timeout(1_200) });
    if (!response.ok) return false;
    const version = await response.json();
    const socket = new URL(version.webSocketDebuggerUrl);
    return /^Chrome\//.test(version.Browser) && socket.protocol === 'ws:' &&
      ['127.0.0.1', 'localhost', '[::1]'].includes(socket.hostname) &&
      Number(socket.port) === port && socket.pathname.startsWith('/devtools/browser/');
  } catch {
    return false;
  }
}

function portIsOccupied() {
  return new Promise(result => {
    const client = createConnection({ host: '127.0.0.1', port });
    const finish = occupied => { client.destroy(); result(occupied); };
    client.setTimeout(800, () => finish(true));
    client.once('error', error => finish(error.code !== 'ECONNREFUSED'));
    client.once('connect', () => finish(true));
  });
}

async function startChrome() {
  if (await isChromeReady()) return 'ready';

  const candidates = [
    process.env.INNA_CHROME_EXE,
    ...[process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA]
      .filter(Boolean).map(folder => join(folder, 'Google', 'Chrome', 'Application', 'chrome.exe')),
    bundledChrome,
  ];
  const executable = candidates.find(path => path && existsSync(path));
  if (!executable) throw new Error('Chrome executable was not found');
  const profileName = executable === bundledChrome ? 'Chrome' : 'Chrome-system';
  const profile = resolve(process.env.INNA_CHROME_PROFILE || join(profileRoot, profileName));

  const { stdout } = await run('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-File', stopScript, '-Profile', profile, '-Port', String(port),
  ], { windowsHide: true, timeout: 15_000 });
  const { restarted } = JSON.parse(stdout.trim());
  if (await isChromeReady()) return 'ready';
  if (await portIsOccupied()) throw new Error('Chrome debugging port is occupied by another process');

  await mkdir(profile, { recursive: true });
  await new Promise((resolve, reject) => {
    const child = spawn(executable, [
      `--user-data-dir=${profile}`, '--remote-debugging-address=127.0.0.1',
      `--remote-debugging-port=${port}`, '--no-first-run', '--no-default-browser-check', 'about:blank',
    ], { detached: true, stdio: 'ignore' });
    child.once('error', reject);
    child.once('spawn', () => { child.unref(); resolve(); });
  });
  const deadline = Date.now() + 12_000;
  while (Date.now() < deadline) {
    if (await isChromeReady()) return restarted ? 'restarted' : 'started';
    await delay(250);
  }
  throw new Error('Chrome opened but its debugging port did not respond');
}

export function ensureChrome() {
  recovery ??= startChrome().finally(() => { recovery = undefined; });
  return recovery;
}
