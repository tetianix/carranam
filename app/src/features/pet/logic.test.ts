import { describe, expect, it } from 'vitest';
import { EATING_MS, hintFor, hintTextEn, pairTime, partnerLabel, petMood, ringProgress, type TodayState } from './logic';

const day = (over: Partial<TodayState> = {}): TodayState => ({
  today: '2026-12-07', portions1: 0, portions2: 0, capacity: 3, isFull: false, sadOn: null, ...over,
});
const at = (hour: number, date = '2026-12-07', epochMs = 1_000_000) => ({ date, hour, epochMs });

describe('pairTime', () => {
  it('uses the pair time zone, not the device time zone (BR-01)', () => {
    const instant = new Date('2026-12-20T23:30:00Z');
    expect(pairTime(instant, 'Europe/Kyiv')).toMatchObject({ date: '2026-12-21', hour: 1 });
    expect(pairTime(instant, 'America/Los_Angeles')).toMatchObject({ date: '2026-12-20', hour: 15 });
  });

  it('reports midnight as hour 0', () => {
    expect(pairTime(new Date('2026-12-07T22:00:00Z'), 'Europe/Kyiv')).toMatchObject({ date: '2026-12-08', hour: 0 });
  });
});

describe('petMood (BA 5.3)', () => {
  it.each([
    [0, 0, 'hungry'], [1, 1, 'hungry'], [2, 0, 'hungry'],
    [2, 1, 'waiting'], [3, 2, 'waiting'], [1, 3, 'waiting'],
  ] as const)('%i + %i portions is %s', (p1, p2, mood) => {
    expect(petMood(day({ portions1: p1, portions2: p2 }), at(12))).toBe(mood);
  });

  it('is happy when the bowl is full', () => {
    expect(petMood(day({ portions1: 3, portions2: 3, isFull: true }), at(12))).toBe('happy');
  });

  it('eats for 1.3 s after a completion, then returns to the normal mood', () => {
    const s = day({ portions1: 1 });
    expect(petMood(s, at(12, undefined, 10_000), 10_000 - 100)).toBe('eating');
    expect(petMood(s, at(12, undefined, 10_000), 10_000 - EATING_MS)).toBe('hungry');
  });

  it('sleeps from 23:00 to 07:00, even with a full bowl', () => {
    const full = day({ portions1: 3, portions2: 3, isFull: true });
    expect(petMood(full, at(23))).toBe('sleeping');
    expect(petMood(full, at(6))).toBe('sleeping');
    expect(petMood(full, at(7))).toBe('happy');
    expect(petMood(full, at(22))).toBe('happy');
  });

  it('still shows eating at night right after a completion', () => {
    expect(petMood(day(), at(23, undefined, 5_000), 4_500)).toBe('eating');
  });

  it('is sad after a missed day until the first portion arrives', () => {
    expect(petMood(day({ sadOn: '2026-12-07' }), at(9))).toBe('sad');
    expect(petMood(day({ sadOn: '2026-12-07', portions2: 1 }), at(9))).toBe('hungry');
    expect(petMood(day({ sadOn: '2026-12-06' }), at(9))).toBe('hungry');
  });

  it('scales thresholds on a double-bowl recovery day', () => {
    expect(petMood(day({ capacity: 6, portions1: 2, portions2: 2 }), at(12))).toBe('hungry');
    expect(petMood(day({ capacity: 6, portions1: 3, portions2: 2 }), at(12))).toBe('waiting');
    expect(petMood(day({ capacity: 6, portions1: 3, portions2: 3 }), at(12))).toBe('waiting');
  });
});

describe('hintFor: each partner sees their own perspective (BA 5.6)', () => {
  const s = day({ portions1: 1, portions2: 2 });

  it('counts what each person still needs', () => {
    expect(hintFor(s, 1)).toEqual({ key: 'bothRemaining', mine: 2, theirs: 1 });
    expect(hintFor(s, 2)).toEqual({ key: 'bothRemaining', mine: 1, theirs: 2 });
  });

  it('matches the copy on the mockups', () => {
    expect(hintTextEn(hintFor(day({ portions1: 1, portions2: 1 }), 1), 'Alex')).toBe('2 more from you and 2 from Alex, then I’m full');
    expect(hintTextEn(hintFor(day({ portions1: 3, portions2: 2 }), 1), 'Alex')).toBe('You’re done. Waiting for 1 more from Alex');
    expect(hintTextEn(hintFor(day({ portions1: 3, portions2: 2 }), 2), 'Kate')).toBe('Kate is done. 1 more from you');
    expect(hintTextEn(hintFor(day({ portions1: 3, portions2: 3, isFull: true }), 2), 'Kate')).toBe('Bowl is full and I’m happy. Streak +1');
  });

  it('never goes negative when a half is over capacity', () => {
    expect(hintFor(day({ capacity: 3, portions1: 6, portions2: 0 }), 1)).toEqual({ key: 'meDone', mine: 0, theirs: 3 });
  });
});

describe('ringProgress', () => {
  it('is the share of the whole bowl', () => {
    expect(ringProgress(day({ portions1: 1, portions2: 1 }))).toBeCloseTo(2 / 6);
    expect(ringProgress(day({ capacity: 6, portions1: 6, portions2: 3 }))).toBeCloseTo(9 / 12);
    expect(ringProgress(day({ portions1: 3, portions2: 3, isFull: true }))).toBe(1);
  });
});

describe('partnerLabel', () => {
  it('prefers the viewer’s own nickname and falls back to the display name', () => {
    expect(partnerLabel('Alex', 'Oleksandr')).toBe('Alex');
    expect(partnerLabel('   ', 'Oleksandr')).toBe('Oleksandr');
    expect(partnerLabel(null, 'Oleksandr')).toBe('Oleksandr');
  });
});
