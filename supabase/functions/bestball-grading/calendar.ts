// The league's frozen season label, never the worker's current calendar year.
export type Sport = 'CFB' | 'NFL' | 'MLB' | 'NBA' | 'NHL' | 'NCAAB' | 'EPL';
export type Window = { start: string; end: string; check: string };
export type Fixture = { event: number | null; kickoff_time: string | null; finished: boolean };
const day = 86400000;
const date = (year: number, month: number, dayOfMonth: number) => Date.UTC(year, month - 1, dayOfMonth);
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const weekdayOnOrAfter = (ms: number, weekday: number) => ms + ((weekday - new Date(ms).getUTCDay() + 7) % 7) * day;
const eastern = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/New_York', year: 'numeric', month: '2-digit', day: '2-digit' });
export const etDay = (time: string) => eastern.format(new Date(time));

function easternCutoff(dayKey: string, hour: number): string {
  const nominal = Date.parse(dayKey + 'T00:00:00Z') + hour * 3600000;
  const format = new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', timeZoneName: 'longOffset' });
  const offset = format.formatToParts(nominal).find(p => p.type === 'timeZoneName')?.value.replace('GMT', '');
  return new Date(`${dayKey}T${String(hour).padStart(2, '0')}:00:00${offset}`).toISOString();
}

export function scoringWindow(sport: Sport, season: string, week: number, startsOn?: string | null, fixtures?: Fixture[], now = new Date()): Window | undefined {
  const year = Number(/^20\d{2}(?=-\d{2}$)/.exec(season)?.[0]);
  if (!Number.isInteger(year) || !Number.isInteger(week) || week < 1) return;
  let start: number, end: number;
  if (sport === 'EPL') {
    // FPL publishes only its current season. Confirm the calendar before using it.
    const opening = fixtures?.filter(f => f.event === 1 && f.kickoff_time).map(f => f.kickoff_time!.slice(0, 4));
    const games = fixtures?.filter(f => f.event === week);
    if (!opening?.length || !opening.every(y => Number(y) === year) || !games?.length ||
        !games.every(f => f.finished && f.kickoff_time)) return;
    const days = games.map(f => etDay(f.kickoff_time!)).sort();
    start = Date.parse(days[0]); end = Date.parse(days[days.length - 1]);
  } else if (sport === 'NBA' || sport === 'MLB') {
    // MLB labels span the preceding winter and the actual spring/summer.
    const opening = sport === 'NBA' ? weekdayOnOrAfter(date(year, 10, 19), 2) : date(year + 1, 3, 25);
    const sunday = weekdayOnOrAfter(opening, 0);
    start = week === 1 ? opening : sunday + ((week - 2) * 7 + 1) * day;
    end = week === 1 ? sunday : start + 6 * day;
  } else {
    let opening: number;
    switch (sport) {
      case 'CFB': opening = weekdayOnOrAfter(date(year, 8, 28), 1) + day; break;
      case 'NFL': opening = weekdayOnOrAfter(date(year, 9, 4), 4) - day; break;
      case 'NHL': opening = weekdayOnOrAfter(date(year, 9, 28), 1); break;
      case 'NCAAB': opening = weekdayOnOrAfter(date(year, 11, 1), 1); break;
    }
    start = opening + (week - 1) * 7 * day;
    end = start + (sport === 'NFL' ? 5 : 6) * day;
  }
  if (startsOn) start = Math.max(start, Date.parse(startsOn));
  if (start > end) return;
  const check = easternCutoff(iso(end + (sport === 'CFB' ? -1 : 1) * day), 4);
  if (now.getTime() < Date.parse(check)) return;
  return { start: iso(start), end: iso(end), check };
}

export function daysOf(window: Window): string[] {
  const dates = [];
  for (let t = Date.parse(window.start); t <= Date.parse(window.end); t += day) dates.push(iso(t));
  return dates;
}
