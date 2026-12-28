const dayMs = 86_400_000;

// Federal production calendar for a five-day working week, Moscow.
// Government resolutions of 24.09.2025 No. 1466 and 17.09.2026 No. 1187.
// The 2027 dates were reconciled against all 365 days in the supplied
// "Производственный календарь 2027 — по месяцам.xlsx" (sheet "Календарь 2027").
const holidays = {
  2026: new Set([
    '01-01', '01-02', '01-03', '01-04', '01-05', '01-06', '01-07', '01-08', '01-09',
    '02-23', '03-09', '05-01', '05-11', '06-12', '11-04', '12-31',
  ]),
  2027: new Set([
    '01-01', '01-02', '01-03', '01-04', '01-05', '01-06', '01-07', '01-08',
    '02-22', '02-23', '03-08', '05-01', '05-03', '05-09', '05-10',
    '06-12', '06-14', '11-04', '11-05', '12-31',
  ]),
};
const workingWeekends = {
  2026: new Set(),
  2027: new Set(['02-20']),
};

function isoDate(date) {
  return date.toISOString().slice(0, 10);
}

export function moscowDate(now = new Date()) {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Moscow', year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(now);
  const values = Object.fromEntries(parts.map(({ type, value }) => [type, value]));
  return `${values.year}-${values.month}-${values.day}`;
}

export function isWorkingDay(date) {
  const year = date.getUTCFullYear();
  if (!holidays[year]) throw new RangeError(`Производственный календарь на ${year} год ещё не добавлен.`);
  const key = isoDate(date).slice(5);
  if (workingWeekends[year].has(key)) return true;
  return date.getUTCDay() !== 0 && date.getUTCDay() !== 6 && !holidays[year].has(key);
}

export function calculateOssDeadline(submission = moscowDate()) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(submission)) throw new RangeError('Дата должна быть в формате ГГГГ-ММ-ДД.');
  const start = new Date(`${submission}T00:00:00Z`);
  if (!Number.isFinite(start.getTime()) || isoDate(start) !== submission) throw new RangeError('Некорректная дата подачи.');
  isWorkingDay(start); // Reject years without a verified calendar.

  const date = new Date(start);
  let count = 0;
  let reviewed;
  while (count < 15) {
    date.setUTCDate(date.getUTCDate() + 1);
    if (isWorkingDay(date)) {
      count++;
      if (count === 5) reviewed = isoDate(date);
    }
  }
  const lastDay = isoDate(date);
  date.setUTCDate(date.getUTCDate() + 1);
  return {
    submission, reviewed, lastDay, earliestStart: isoDate(date),
    calendarDays: (date.getTime() - start.getTime()) / dayMs,
  };
}

export function describeOssDeadline(result) {
  const local = iso => iso.split('-').reverse().join('.');
  return [
    `Дата подачи: ${local(result.submission)}`,
    `5-й рабочий день: ${local(result.reviewed)}`,
    `15-й рабочий день: ${local(result.lastDay)}`,
    `Минимальная дата старта: ${local(result.earliestStart)}`,
    `Ограничение: ${result.calendarDays} календарных дней.`,
  ].join('\n');
}
