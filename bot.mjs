import { readFile } from 'node:fs/promises';
import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { closeSession, confirmLogin, isConfirmationAvailable, loginMethods, openLogin } from './browser.mjs';
import { describeVpn, readVpnStatus, readNgateCredentials, saveNgateCredentials, runConnectScript, waitForVpn } from './vpn.mjs';
import { ensureChrome, isChromeReady } from './chrome.mjs';
import { calculateOssDeadline, describeOssDeadline } from './oss-calendar.mjs';
import { updateOssLimit } from './oss.mjs';

const startedAt = Math.floor(Date.now() / 1000);
const codeLifetime = 5 * 60_000;
const maxMessageAge = 120;
const temporaryLoginLifetime = 2 * 60_000;
const menus = {
  main: [['🔐 Админка', '🌐 VPN / NGate'], ['🖥 Chrome']],
  vpn: [['Подключить VPN', 'Статус VPN'], ['Сменить логин и пароль NGate'], ['Отменить подключение VPN'], ['⬅ Главное меню']],
  admin: [['Войти в админку'], ['Войти под другой учётной записью'], ['Рассчитать срок ОСС'], ['Рассчитать и сохранить срок ОСС'], ['⬅ Главное меню']],
  chrome: [['Статус Chrome', 'Восстановить Chrome'], ['⬅ Главное меню']],
  input: [['❌ Отмена']],
};
const menuCommands = new Map([
  ['🔐 Админка', '/admin'], ['🌐 VPN / NGate', '/vpn'], ['🖥 Chrome', '/chrome'],
  ['📅 ОСС', '/oss_menu'], ['⬅ Главное меню', '/start'], ['❌ Отмена', '/cancel'],
  ['Подключить VPN', '/vpn_open'], ['Статус VPN', '/vpn_status'],
  ['Отменить подключение VPN', '/vpn_cancel'],
  ['Сменить логин и пароль NGate', '/vpn_change'],
  ['Войти в админку', '/login'], ['Войти под другой учётной записью', '/login_other'],
  ['Статус Chrome', '/chrome_status'], ['Восстановить Chrome', '/chrome_recover'],
  ['Рассчитать срок ОСС', '/oss_calc'], ['Рассчитать и сохранить срок ОСС', '/oss'],
]);
const menuTitles = {
  main: 'Выбери раздел.', admin: 'Панель управления и задачи ОСС.',
  vpn: 'КриптоПро NGate', chrome: 'Chrome · порт 9222',
};
const methodPrompts = {
  sms: {
    opening: 'Открываю панель управления и запрашиваю SMS.',
    instructions: 'Сайт отправил SMS. Отправь в чат шестизначный код.',
  },
  call: {
    opening: 'Открываю панель управления и запрашиваю входящий звонок.',
    instructions: 'Сайт запросил звонок. Отправь в чат последние четыре цифры входящего номера.',
  },
};

async function run({ token, configDir, accounts, check }) {
  const byAlias = new Map(accounts.map(account => [account.alias.toLowerCase(), account]));
  const endpoint = `https://api.telegram.org/bot${token}`;
  let pending;
  let authenticated;
  let offset;
  let stopping = false;
  let vpnWatch;
  const temporaryLogins = new Map();

  async function telegram(method, data = {}, timeout = 12_000) {
    try {
      const response = await fetch(`${endpoint}/${method}`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(data),
        signal: AbortSignal.timeout(timeout),
      });
      const result = await response.json();
      if (response.ok && result.ok) return result.result;
      throw new Error();
    } catch {
      throw new Error(`Telegram method ${method} failed`);
    }
  }

  const send = (chatId, text, extra = {}) => telegram('sendMessage', { chat_id: chatId, text, ...extra });

  function showMenu(chatId, section, text = menuTitles[section]) {
    return send(chatId, text, {
      reply_markup: { keyboard: menus[section].map(row => row.map(text => ({ text }))), resize_keyboard: true, is_persistent: true },
    });
  }

  function prompt(chatId, text) {
    return showMenu(chatId, 'input', text);
  }

  function offerLoginMethods(chatId, alias, action = 'login') {
    return send(chatId, 'Выбери способ подтверждения входа.', {
      reply_markup: { inline_keyboard: [[
        { text: 'SMS', callback_data: `${action}:sms:${alias}` },
        { text: 'Входящий звонок', callback_data: `${action}:call:${alias}` },
      ]] },
    });
  }

  async function allowedAccounts(id) {
    try {
      const file = await readFile(join(configDir, `access-${id}.json`), 'utf8');
      return JSON.parse(file.replace(/^\uFEFF/, '')).filter(alias => byAlias.has(alias));
    } catch (error) {
      if (error.code === 'ENOENT') return [];
      throw new Error('Access configuration could not be read');
    }
  }

  async function cancelPending() {
    const previous = pending;
    pending = undefined;
    await closeSession(previous?.session);
  }

  async function expireInputs() {
    if (pending && Date.now() >= pending.expiresAt) {
      const { userId } = pending;
      await cancelPending();
      await showMenu(userId, 'admin', 'Время ввода кода истекло. Начни вход заново.').catch(() => {});
    }
    for (const [userId, entry] of temporaryLogins) {
      if (entry.expiresAt <= Date.now()) {
        temporaryLogins.delete(userId);
        await showMenu(userId, entry.mode === 'vpn' ? 'vpn' : 'admin', 'Время ввода данных истекло. Начни заново.').catch(() => {});
      }
    }
  }

  async function runOss(chatId, session) {
    try {
      const deadline = calculateOssDeadline();
      await send(chatId, describeOssDeadline(deadline) + '\nПроверяю настройку в админке.');
      const result = await updateOssLimit(session.page, deadline.calendarDays);
      await send(chatId, result.changed
        ? `Ограничение первого ОСС сохранено и проверено: ${result.previous} → ${result.current}. Последующие ОСС: ${result.following}.`
        : `Ограничение первого ОСС уже соответствует расчёту: ${result.current}.`);
    } catch (error) {
      console.error(`OSS update failed (${error.name})`);
      await send(chatId, error instanceof RangeError ? error.message
        : 'Не удалось сохранить или проверить настройку первого ОСС. Проверь текущее значение в админке.');
    }
  }

  async function runVpn(chatId, command) {
    try {
      if (command === '/vpn_status') {
        await send(chatId, describeVpn(await readVpnStatus()));
        return;
      }
      if (command === '/vpn_cancel') {
        if (!vpnWatch) {
          await send(chatId, 'Активной попытки подключения нет.');
          return;
        }
        vpnWatch.abort();
        await send(chatId, 'Попытка подключения отменена. Можно проверить статус VPN.');
        return;
      }
      if (vpnWatch) {
        await send(chatId, 'Уже жду подключения NGate. Текущее состояние можно узнать командой /vpn_status.');
        return;
      }
      const current = await readVpnStatus();
      if (current.state === 'connected') {
        await send(chatId, 'Туннель NGate уже подключён.');
        return;
      }
      await send(chatId, 'Запускаю NGate. После входа подтверди подключение в САКУРА.');
      vpnWatch = new AbortController();
      const { signal } = vpnWatch;
      void (async () => {
        const script = await runConnectScript(signal, await readNgateCredentials());
        const result = script.state === 'finished' ? await waitForVpn(signal) : await readVpnStatus();
        if (signal.aborted) return;
        if (result.state === 'connected') {
          await send(chatId, describeVpn(result));
          return;
        }
        const prefix = script.state === 'script-missing' ? 'Файл Connect-NGate.ps1 не найден.\n'
          : script.state === 'password-missing' ? 'В настройках приложения нужно ввести пароль NGate.\n'
          : script.state === 'disconnect-required' ? 'Для подключения под новым логином сначала отключи текущий NGate.\n'
          : script.state === 'profile-missing' ? 'Не найден единственный профиль vpn-k.mos.ru в NGate. Проверь настройки клиента.\n'
          : script.state === 'dialog-unfocused' ? 'Не удалось активировать окно входа NGate. Проверь, что рабочий стол разблокирован и окно NGate доступно.\n'
          : script.state === 'submit-unfocused' ? 'Пароль мог быть введён, но окно NGate осталось неактивным. Проверь форму входа на компьютере.\n'
          : script.state === 'password-entry-failed' ? 'Не удалось ввести или отправить пароль в NGate. Проверь окно входа.\n'
          : script.state === 'dialog-still-open' ? 'Окно аутентификации осталось открытым. Проверь, введён ли пароль, и подтвердилось ли подключение в САКУРА.\n'
          : script.state === 'dialog-not-found' ? 'За 60 секунд не удалось открыть окно аутентификации NGate.\n'
          : script.state === 'script-timeout' ? 'Сценарий NGate не завершился за две минуты.\n'
          : script.state === 'script-error' && script.stage === 'restore-clipboard' ? 'Пароль мог быть вставлен, но произошла ошибка при восстановлении буфера обмена. Проверь окно NGate.\n'
          : script.state === 'script-error' && script.stage === 'submit-dialog' ? 'Не удалось отправить заполненную форму NGate. Проверь кнопку OK в окне входа.\n'
          : script.state === 'script-error' ? 'Connect-NGate.ps1 завершился с ошибкой.\n' : '';
        await send(chatId, prefix + describeVpn(result));
      })().catch(() => {
        if (!signal.aborted) return send(chatId, 'Не удалось выполнить скрипт или проверить VPN в Windows.').catch(() => {});
      }).finally(() => { vpnWatch = undefined; });
    } catch {
      await send(chatId, 'Не удалось запустить NGate или проверить VPN на компьютере.');
    }
  }

  async function handleChoice(query) {
    const message = query.message;
    const userId = query.from?.id;
    const answer = text => telegram('answerCallbackQuery', { callback_query_id: query.id, text });
    const choice = /^(login|oss):(sms|call|account):([a-z0-9_-]{1,32})$/.exec(query.data ?? '');
    const now = Math.floor(Date.now() / 1000);
    if (!choice || message?.chat.type !== 'private' || message.chat.id !== userId ||
        message.date < startedAt || now - message.date > maxMessageAge) {
      await answer('Открой новое меню командой /login.');
      return;
    }
    const [, action, kind, alias] = choice;
    const aliases = await allowedAccounts(userId);
    const temporary = temporaryLogins.get(userId);
    const oneTimeAccount = temporary?.alias === alias && temporary.promptId === message.message_id &&
      temporary.expiresAt > Date.now() ? temporary.account : undefined;
    if (!aliases.length || (!aliases.includes(alias) && !oneTimeAccount)) {
      await answer('Нет доступа к этой учётной записи.');
      return;
    }
    if (temporary && !temporary.alias && temporary.expiresAt > Date.now()) {
      await answer('Сначала заверши текущий ввод или нажми «Отмена».');
      return;
    }
    await expireInputs();
    if (pending) {
      await answer(pending.userId === userId ? 'Уже жду код для твоей попытки.' : 'Другая попытка уже запущена.');
      return;
    }

    const chatId = message.chat.id;
    if (oneTimeAccount) temporaryLogins.delete(userId);
    await answer();
    await telegram('editMessageReplyMarkup', { chat_id: chatId, message_id: message.message_id }).catch(() => {});
    if (kind === 'account') {
      await offerLoginMethods(chatId, alias, action);
      return;
    }
    const method = loginMethods[kind];
    const prompts = methodPrompts[kind];
    await send(chatId, prompts.opening);
    try {
      const session = await openLogin(oneTimeAccount ?? byAlias.get(alias), method);
      pending = { userId, session, action, expiresAt: Date.now() + codeLifetime };
      const question = await prompt(chatId, prompts.instructions);
      pending.promptId = question.message_id;
    } catch (error) {
      console.error(error.message);
      await cancelPending();
      await showMenu(chatId, 'admin', 'Не удалось открыть форму подтверждения. Проверь доступ к сайту, Chrome и данные учётной записи.');
    }
  }

  async function handle(message) {
    if (message.chat.type !== 'private' || message.from?.is_bot || !message.text) return;
    const now = Math.floor(Date.now() / 1000);
    if (message.date < startedAt || now - message.date > maxMessageAge) return;
    const userId = message.from?.id;
    const chatId = message.chat.id;
    if (!Number.isSafeInteger(userId) || userId <= 0 || userId !== chatId) return;

    const rawText = message.text.trim();
    const text = menuCommands.get(rawText) ?? rawText;
    const aliases = await allowedAccounts(userId);
    if (!aliases.length) {
      if (text === '/start') await send(chatId, `Твой Telegram ID — ${userId}. Передай его владельцу приложения, чтобы получить доступ.`);
      return;
    }

    await expireInputs();
    const temporary = temporaryLogins.get(userId);
    // Keep an active input tied to its owner and prevent menu labels becoming credentials.
    const inputActive = pending?.userId === userId || (temporary && !temporary.alias && temporary.expiresAt > Date.now());
    if (inputActive && text !== '/cancel' && (menuCommands.has(rawText) || /^\/(?:start|help|admin|vpn|chrome|oss_menu|login|login_other|oss|oss_calc|vpn_open|vpn_status|vpn_change|chrome_status|chrome_recover)(?:\s|$)/i.test(text))) {
      await prompt(chatId, 'Сначала заверши текущий ввод или нажми «Отмена».');
      return;
    }
    if (text === '/start' || text === '/help') {
      await showMenu(chatId, 'main');
      return;
    }
    if (text === '/admin' || text === '/vpn' || text === '/chrome' || text === '/oss_menu') {
      const section = text === '/oss_menu' ? 'admin' : text.slice(1);
      await showMenu(chatId, section);
      return;
    }
    if (text === '/oss_calc') {
      try { await send(chatId, describeOssDeadline(calculateOssDeadline())); }
      catch (error) { await send(chatId, error.message); }
      return;
    }
    if (text === '/login_other') {
      if (pending) {
        await send(chatId, 'Уже есть активная попытка входа. Дождись её завершения.');
        return;
      }
      const question = await prompt(chatId, 'Отправь логин другой учётной записи.');
      temporaryLogins.set(userId, { promptId: question.message_id, expiresAt: Date.now() + temporaryLoginLifetime });
      return;
    }
    if (text === '/vpn_change') {
      if (vpnWatch) {
        await send(chatId, 'Дождись завершения текущего подключения NGate.');
        return;
      }
      if (pending) {
        await send(chatId, 'Уже есть активная попытка входа. Дождись её завершения.');
        return;
      }
      const question = await prompt(chatId, 'Отправь новый логин КриптоПро NGate.');
      temporaryLogins.set(userId, { mode: 'vpn', promptId: question.message_id, expiresAt: Date.now() + temporaryLoginLifetime });
      return;
    }
    if (text === '/chrome_status') {
      await send(chatId, await isChromeReady() ? 'Chrome отвечает на порте 9222.' : 'Chrome не отвечает на порте 9222.');
      return;
    }
    if (text === '/chrome_recover') {
      try {
        const result = await ensureChrome();
        const descriptions = { ready: 'Chrome уже отвечает.', started: 'Chrome запущен.', restarted: 'Chrome перезапущен.' };
        await send(chatId, descriptions[result]);
      } catch (error) {
        console.error(error.message);
        await send(chatId, 'Не удалось восстановить Chrome. Проверь, свободен ли порт 9222 и установлен ли Chrome.');
      }
      return;
    }
    if (text === '/vpn_open' || text === '/vpn_status' || text === '/vpn_cancel') {
      await runVpn(chatId, text);
      return;
    }
    if (text === '/cancel') {
      if (temporaryLogins.delete(userId)) {
        await showMenu(chatId, temporary?.mode === 'vpn' ? 'vpn' : 'admin', 'Ввод данных отменён.');
        return;
      }
      if (pending?.userId !== userId) {
        await showMenu(chatId, 'main', 'У тебя нет активной попытки входа.');
        return;
      }
      await cancelPending();
      await showMenu(chatId, 'admin', 'Попытка входа отменена.');
      return;
    }

    if (temporary && !temporary.alias && message.message_id > temporary.promptId) {
      await telegram('deleteMessage', { chat_id: chatId, message_id: message.message_id }).catch(() => {});
      if (temporary.expiresAt <= Date.now() || !text || message.text.length > 1024) {
        temporaryLogins.delete(userId);
        await showMenu(chatId, temporary.mode === 'vpn' ? 'vpn' : 'admin', 'Время ввода истекло. Начни заново.');
        return;
      }
      if (!temporary.login) {
        const question = await prompt(chatId, temporary.mode === 'vpn'
          ? 'Отправь новый пароль NGate. Он будет сохранён в зашифрованном виде на рабочем компьютере.'
          : 'Отправь пароль. Он нужен только для одной попытки входа.');
        temporary.login = text;
        temporary.promptId = question.message_id;
      } else if (temporary.mode === 'vpn') {
        temporaryLogins.delete(userId);
        try {
          await saveNgateCredentials({ login: temporary.login, password: message.text });
          await showMenu(chatId, 'vpn', 'Данные NGate сохранены. Они будут использованы при следующем подключении.');
        } catch {
          await showMenu(chatId, 'vpn', 'Не удалось сохранить данные NGate. Повтори ввод.');
        }
      } else {
        const alias = `other-${randomBytes(8).toString('hex')}`;
        const question = await offerLoginMethods(chatId, alias);
        temporary.alias = alias;
        temporary.account = { login: temporary.login, password: message.text };
        temporary.promptId = question.message_id;
      }
      return;
    }

    const login = /^\/(login|oss)(?:\s+([a-zA-Z0-9_-]{1,32}))?$/i.exec(text);
    if (login) {
      const action = login[1].toLowerCase();
      if (pending) {
        await send(chatId, pending.userId === userId ? 'Уже жду код для твоей попытки входа.' : 'Другая попытка входа уже запущена.');
        return;
      }
      if (action === 'oss' && !login[2] && authenticated?.userId === userId && !authenticated.page.isClosed()) {
        await runOss(chatId, authenticated);
        return;
      }
      const alias = login[2]?.toLowerCase() ?? (aliases.length === 1 ? aliases[0] : undefined);
      if (!alias || !aliases.includes(alias)) {
        await send(chatId, 'Выбери учётную запись.', {
          reply_markup: { inline_keyboard: aliases.map(name => [{ text: name, callback_data: `${action}:account:${name}` }]) },
        });
        return;
      }
      if (action === 'oss') {
        try { calculateOssDeadline(); }
        catch (error) { await send(chatId, error.message); return; }
      }
      await offerLoginMethods(chatId, alias, action);
      return;
    }

    if (pending?.userId === userId && message.message_id > pending.promptId && !/^\d{4}$|^\d{6}$/.test(text)) {
      await send(chatId, `Отправь код из ${pending.session.method.digits} цифр или нажми «Отмена».`);
      return;
    }
    if (!/^\d{4}$|^\d{6}$/.test(text)) return;
    await telegram('deleteMessage', { chat_id: chatId, message_id: message.message_id }).catch(() => {});
    if (pending?.userId !== userId || message.message_id <= pending.promptId) {
      await showMenu(chatId, 'main', 'Нет активного запроса кода. Выбери вход в админку.');
      return;
    }
    if (text.length !== pending.session.method.digits) {
      await send(chatId, `Для этого способа нужно цифр: ${pending.session.method.digits}. Отправь код в чат.`);
      return;
    }
    let success;
    try {
      success = await confirmLogin(pending.session, text);
    } catch (error) {
      console.error(`Login confirmation interrupted (${error.name})`);
      await cancelPending();
      await showMenu(chatId, 'admin', 'Не удалось проверить результат входа в браузере. Запусти новую попытку.');
      return;
    }
    if (!success) {
      if (Date.now() < pending.expiresAt && await isConfirmationAvailable(pending.session)) {
        console.log('Confirmation did not complete; the original form is still available');
        await send(chatId, 'Сайт не подтвердил вход. Проверь код и отправь его в чат. Для новой попытки нажми «Отмена».');
        return;
      }
      console.log('Confirmation did not complete; the original form is unavailable');
      await cancelPending();
      await showMenu(chatId, 'admin', 'Панель управления не открылась. Запусти новую попытку.');
      return;
    }
    await closeSession(authenticated);
    const action = pending.action;
    authenticated = { ...pending.session, userId };
    pending = undefined;
    console.log('Dashboard verified after login');
    await showMenu(chatId, 'admin', 'Вход выполнен. Панель управления открыта на рабочем компьютере.');
    if (action === 'oss') await runOss(chatId, authenticated);
  }

  const bot = await telegram('getMe');
  console.log(`Telegram confirmed @${bot.username}`);
  if (check) return;
  const webhook = await telegram('getWebhookInfo');
  if (webhook.url) throw new Error('An existing webhook prevents local polling');
  const stop = () => {
    stopping = true;
    vpnWatch?.abort();
  };
  process.once('SIGINT', stop);
  process.once('SIGTERM', stop);
  console.log('Listening for private messages');
  while (!stopping) {
    await expireInputs();
    try {
      const updates = await telegram('getUpdates', {
        offset, timeout: 15, allowed_updates: ['message', 'callback_query'],
      }, 22_000);
      for (const update of updates) {
        if (stopping) break;
        offset = update.update_id + 1;
        if (update.message) {
          await handle(update.message).catch(error => console.error(error.message));
        } else if (update.callback_query) {
          await handleChoice(update.callback_query).catch(error => console.error(error.message));
        }
      }
    } catch (error) {
      console.error(error.message);
      await delay(3_000);
    }
  }
  await cancelPending();
  await closeSession(authenticated);
}

try {
  let input = '';
  for await (const chunk of process.stdin.setEncoding('utf8')) input += chunk;
  const settings = JSON.parse(input.replace(/^\uFEFF/, ''));
  input = '';
  await run(settings);
} catch (error) {
  console.error(error instanceof SyntaxError ? 'Invalid service configuration' : error.message);
  process.exitCode = 1;
}
