import { execFile, spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { stat } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);
const script = fileURLToPath(new URL('./vpn.ps1', import.meta.url));
const bundledConnectScript = fileURLToPath(new URL('./Connect-NGate.ps1', import.meta.url));
const settingsScript = fileURLToPath(new URL('./service.ps1', import.meta.url));

export async function readNgateCredentials() {
  const { stdout } = await run('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-File', settingsScript, '-Action', 'NgateRead',
  ], { windowsHide: true, timeout: 15_000 });
  return JSON.parse(stdout.trim());
}

export async function saveNgateCredentials(credentials) {
  await new Promise((resolve, reject) => {
    const child = spawn('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-File', settingsScript, '-Action', 'NgateWrite',
    ], { windowsHide: true, stdio: ['pipe', 'ignore', 'ignore'] });
    child.once('error', reject);
    child.once('close', code => code === 0 ? resolve() : reject(new Error('NGate credential save failed')));
    child.stdin.on('error', reject);
    child.stdin.end(JSON.stringify(credentials), 'utf8');
  });
}

export async function runConnectScript(signal, credentials) {
  const bundled = !process.env.NGATE_CONNECT_SCRIPT && existsSync(bundledConnectScript);
  const path = resolve(process.env.NGATE_CONNECT_SCRIPT || bundledConnectScript);
  if (bundled && !credentials?.password) return { state: 'password-missing' };
  const file = await stat(path).catch(error => {
    if (error.code === 'ENOENT') return undefined;
    throw error;
  });
  if (!file?.isFile()) return { state: 'script-missing' };

  return new Promise((resolve, reject) => {
    const child = spawn('powershell.exe', ['-NoProfile', '-STA', '-File', path], {
      cwd: dirname(path), stdio: [bundled ? 'pipe' : 'ignore', 'ignore', bundled ? 'pipe' : 'ignore'], windowsHide: true, signal,
    });
    let diagnostic = '';
    child.stderr?.setEncoding('utf8');
    child.stderr?.on('data', chunk => {
      diagnostic = (diagnostic + chunk).slice(-4096);
    });
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      child.kill();
    }, 120_000);
    child.once('error', error => {
      clearTimeout(timer);
      reject(error);
    });
    child.once('close', code => {
      clearTimeout(timer);
      const states = {
        0: 'finished', 3: 'disconnect-required', 4: 'profile-missing',
        5: 'dialog-unfocused', 6: 'password-entry-failed',
        7: 'dialog-still-open', 8: 'dialog-not-found', 9: 'submit-unfocused',
      };
      const failure = /^NGATE_FAILURE:([a-z-]+):([A-Za-z]+Exception)\s*$/m.exec(diagnostic);
      if (failure) console.error(`NGate failure at ${failure[1]} (${failure[2]})`);
      resolve({ state: timedOut ? 'script-timeout' : states[code] ?? 'script-error', stage: failure?.[1] });
    });
    if (bundled) {
      child.stdin.on('error', () => {});
      child.stdin.end(JSON.stringify(credentials), 'utf8');
    }
  });
}

export async function readVpnStatus() {
  const { stdout } = await run('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-File', script,
  ], { windowsHide: true, timeout: 18_000 });
  return JSON.parse(stdout.trim());
}

export async function waitForVpn(signal) {
  const deadline = Date.now() + 2 * 60_000;
  while (!signal.aborted && Date.now() < deadline) {
    const status = await readVpnStatus();
    if (status.state !== 'disconnected') return status;
    await delay(4_000, undefined, { signal });
  }
  return { state: 'disconnected' };
}

export function describeVpn({ state }) {
  if (state === 'adapter-missing') return 'Windows не видит сетевой адаптер КриптоПро NGate.';
  if (state === 'disconnected') return 'Туннель NGate отключён.';
  return 'Туннель NGate подключён.';
}
