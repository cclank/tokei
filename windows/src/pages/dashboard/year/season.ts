// The menu invitation needs only this date check. Keep the full reader lazy.
export function season(date = new Date()) {
  const month = date.getMonth();
  return { year: date.getFullYear() - (month === 0 ? 1 : 0), featured: month === 11 || (month === 0 && date.getDate() <= 7) };
}

export function selectableYears(known: number[] = [], current = season().year) {
  const years = new Set([current, ...known.filter(year => Number.isInteger(year) && year > 2000 && year < 10000)]);
  return [...years].sort((a, b) => b - a);
}
