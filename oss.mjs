import { portal } from './browser.mjs';

const ossUrl = `${portal}/oss/lists/new`;
const title = 'Ограничение даты для старта ОСС';
const firstLabel = 'Количество календарных дней от даты подачи заявки до старта первого ОСС:';
const followingLabel = 'Количество календарных дней от даты подачи заявки до старта последующих ОСС:';

function fields(modal) {
  const rows = modal.locator('.modalSettingsEditBox');
  return {
    first: rows.filter({ hasText: firstLabel }).locator('input'),
    following: rows.filter({ hasText: followingLabel }).locator('input'),
  };
}

async function openSettings(page) {
  const modal = page.locator('.modalSettingsEditModal').filter({ hasText: title });
  if (!await modal.isVisible()) {
    await page.locator('.button_setting button').click();
    await page.getByText(title, { exact: true }).filter({ visible: true }).click();
    await modal.waitFor({ state: 'visible' });
  }
  return modal;
}

export async function updateOssLimit(page, calendarDays) {
  if (!Number.isSafeInteger(calendarDays) || calendarDays < 1) throw new Error('Invalid calendar-day limit');
  await page.goto(ossUrl, { waitUntil: 'domcontentloaded' });
  await page.waitForURL(ossUrl);
  const modal = await openSettings(page);
  const { first, following } = fields(modal);
  const previous = await first.inputValue();
  const other = await following.inputValue();
  const target = String(calendarDays);
  if (previous !== target) {
    await first.fill(target);
    if (await first.inputValue() !== target || await following.inputValue() !== other) {
      throw new Error('Failed to validate OSS settings before saving');
    }
    await modal.getByRole('button', { name: 'Сохранить', exact: true }).click();
    await modal.waitFor({ state: 'hidden' });
    await page.reload({ waitUntil: 'domcontentloaded' });
    await page.waitForURL(ossUrl);
    const saved = await openSettings(page);
    const savedFields = fields(saved);
    if (await savedFields.first.inputValue() !== target || await savedFields.following.inputValue() !== other) {
      throw new Error('Saved OSS settings could not be verified');
    }
    await saved.getByRole('button', { name: 'Отмена', exact: true }).click();
  } else {
    await modal.getByRole('button', { name: 'Отмена', exact: true }).click();
  }
  return { previous, current: target, following: other, changed: previous !== target };
}
