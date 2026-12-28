import { chromium } from 'playwright-core';
import { cdpEndpoint, ensureChrome } from './chrome.mjs';

export const portal = 'https://int.ed.mos.ru';
const provider = 'https://sudir.mos.ru';
const passwordPath = '/blitz/login/methods/password';
const dashboardTitle = 'Панель управления';
const stepTimeout = 12_000;
const codeInputSelector = 'input:is([type="text"], [type="tel"], [type="number"], [type="password"], :not([type])):visible:enabled';

export const loginMethods = {
  sms: {
    path: '/blitz/login/methods2/sms',
    codePath: '/blitz/login/methods2/sms',
    button: 'Код в SMS',
    digits: 6,
  },
  call: {
    path: '/blitz/login/methods2/flashCall',
    codePath: '/blitz/login/method/flashCall',
    button: 'Вход по входящему звонку',
    digits: 4,
  },
};

function onProvider(url, path) {
  return url.origin === provider && url.pathname === path;
}

export async function openLogin(account, method) {
  let browser;
  let context;
  let stage = 'connect to Chrome';
  try {
    await ensureChrome();
    browser = await chromium.connectOverCDP(cdpEndpoint, { timeout: 5_000 });
    stage = 'open admin sign-in';
    context = await browser.newContext();
    context.setDefaultTimeout(stepTimeout);
    const page = await context.newPage();
    await page.goto(portal, { waitUntil: 'domcontentloaded', timeout: stepTimeout });
    await page.getByRole('button', { name: 'Войти', exact: true }).click();
    await page.waitForURL(url => onProvider(url, passwordPath), { timeout: stepTimeout });

    stage = 'submit credentials';
    const password = page.locator('form input[type=password]');
    const login = page.getByRole('textbox', { name: 'Логин', exact: true });
    const switchUser = page.getByRole('button', { name: 'Сменить пользователя', exact: true });
    await login.or(switchUser).first().waitFor();
    if (await switchUser.isVisible()) await switchUser.click();
    await login.fill(account.login);
    await password.fill(account.password);
    await page.getByRole('button', { name: 'Войти', exact: true }).click();

    stage = 'open second-factor screen';
    const methodPage = url => onProvider(url, method.path) || onProvider(url, method.codePath);
    const secondFactor = url => methodPage(url) || (url.origin === provider && url.pathname.startsWith('/blitz/login/methods2/'));
    await page.waitForURL(secondFactor, { timeout: stepTimeout });
    stage = 'select the confirmation method';
    if (!methodPage(new URL(page.url()))) {
      await page.getByRole('button', { name: method.button, exact: true }).click();
      await page.waitForURL(methodPage, { timeout: stepTimeout });
    }
    if (method === loginMethods.call && !onProvider(new URL(page.url()), method.codePath)) {
      stage = 'request a call';
      await page.getByRole('button', { name: 'Продолжить', exact: true }).click();
    }
    stage = 'detect confirmation inputs';
    await page.waitForURL(url => onProvider(url, method.codePath), { timeout: stepTimeout });
    const inputs = page.locator(codeInputSelector);
    await inputs.nth(method.digits - 1).waitFor();
    return { browser, context, page, method };
  } catch (error) {
    await context?.close().catch(() => {});
    await browser?.close().catch(() => {});
    throw new Error(`Browser login stopped at: ${stage} (${error.name})`);
  }
}

export async function confirmLogin(session, code) {
  const { page, method } = session;
  if (code.length !== method.digits || !onProvider(new URL(page.url()), method.codePath)) return false;
  const fields = page.locator(codeInputSelector);
  if (await fields.count() !== method.digits) return false;
  try {
    // Clear a rejected code before entering a new one so partial input does not submit it again.
    for (let index = 0; index < code.length; index++) {
      const field = fields.nth(index);
      if (await field.inputValue()) await field.fill('');
    }
    for (let index = 0; index < code.length; index++) {
      await fields.nth(index).selectText();
      await page.keyboard.insertText(code[index]);
    }
    if (await waitForDashboard(page, 1_500)) return true;
    const submit = page.getByRole('button', { name: 'Подтвердить', exact: true });
    if (onProvider(new URL(page.url()), method.codePath) && await submit.isVisible() && await submit.isEnabled()) {
      await submit.click({ timeout: 1_500 });
    }
  } catch (error) {
    if (page.isClosed()) throw error;
    // The last digit can submit the form and remove its controls before the action finishes.
    if (await waitForDashboard(page, stepTimeout)) return true;
    if (error.name !== 'TimeoutError') throw error;
    return false;
  }

  return waitForDashboard(page, stepTimeout);
}

export async function isConfirmationAvailable(session) {
  const { page, method } = session;
  if (page.isClosed() || !onProvider(new URL(page.url()), method.codePath)) return false;
  try {
    const fields = page.locator(codeInputSelector);
    return await fields.count() === method.digits;
  } catch {
    return false;
  }
}

async function waitForDashboard(page, timeout) {
  try {
    await page.waitForFunction(({ origin, title }) => {
      return location.origin === origin && document.title.trim() === title;
    }, { origin: portal, title: dashboardTitle }, { timeout });
    return true;
  } catch (error) {
    if (error.name !== 'TimeoutError') throw error;
    return false;
  }
}

export async function closeSession(session) {
  if (!session) return;
  await session.context.close().catch(() => {});
  await session.browser.close().catch(() => {});
}
