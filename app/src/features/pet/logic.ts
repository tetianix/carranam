// Client-side pet logic. Mirrors docs/TECH_SPEC.md sections 7.5 and 12.3.
// Game state (portions, streak, level) always comes from the server; this module only presents it.

export type PetMood = 'hungry' | 'waiting' | 'eating' | 'happy' | 'sleeping' | 'sad';
export type Slot = 1 | 2;

export interface TodayState {
  today: string;          // pair-local date, YYYY-MM-DD
  portions1: number;
  portions2: number;
  capacity: 3 | 6;
  isFull: boolean;
  sadOn: string | null;   // pair-local date on which the pet is sad
}

export interface PairTime {
  date: string;           // YYYY-MM-DD in the pair's time zone
  hour: number;           // 0–23 in the pair's time zone
  epochMs: number;
}

export const EATING_MS = 1300;
export const SLEEP_FROM_HOUR = 23;
export const SLEEP_TO_HOUR = 7;

/** Current date and hour in an IANA time zone. */
export function pairTime(now: Date, timeZone: string): PairTime {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23',
  }).formatToParts(now);
  const get = (type: string) => parts.find((p) => p.type === type)!.value;
  return { date: `${get('year')}-${get('month')}-${get('day')}`, hour: Number(get('hour')), epochMs: now.getTime() };
}

/** Mood shown on the Today screen (BA 5.3). */
export function petMood(s: TodayState, now: PairTime, justCompletedAt?: number): PetMood {
  if (justCompletedAt !== undefined && now.epochMs - justCompletedAt >= 0 && now.epochMs - justCompletedAt < EATING_MS) {
    return 'eating';
  }
  if (now.hour >= SLEEP_FROM_HOUR || now.hour < SLEEP_TO_HOUR) return 'sleeping';
  if (s.isFull) return 'happy';
  const total = s.portions1 + s.portions2;
  if (s.sadOn === now.date && total === 0) return 'sad';
  // 0–2 of 6 portions is hungry on a normal day; the threshold scales on a double-bowl day.
  if (total <= (2 * s.capacity) / 3) return 'hungry';
  return 'waiting';
}

export type HintKey = 'full' | 'meDone' | 'partnerDone' | 'bothRemaining';

export interface Hint {
  key: HintKey;
  mine: number;      // portions the viewer still needs
  theirs: number;    // portions the partner still needs
}

/** Hint from the viewer's perspective (TECH_SPEC 12.3). */
export function hintFor(s: TodayState, viewer: Slot): Hint {
  const myPortions = viewer === 1 ? s.portions1 : s.portions2;
  const theirPortions = viewer === 1 ? s.portions2 : s.portions1;
  const mine = Math.max(0, s.capacity - myPortions);
  const theirs = Math.max(0, s.capacity - theirPortions);
  const key: HintKey =
    mine === 0 && theirs === 0 ? 'full' : mine === 0 ? 'meDone' : theirs === 0 ? 'partnerDone' : 'bothRemaining';
  return { key, mine, theirs };
}

/** English copy used in the mockups. Production copy lives in i18n files. */
export function hintTextEn(h: Hint, partner: string): string {
  switch (h.key) {
    case 'full': return 'Bowl is full and I’m happy. Streak +1';
    case 'meDone': return `You’re done. Waiting for ${h.theirs} more from ${partner}`;
    case 'partnerDone': return `${partner} is done. ${h.mine} more from you`;
    case 'bothRemaining': return `${h.mine} more from you and ${h.theirs} from ${partner}, then I’m full`;
  }
}

/** Fill of today's ring in the week strip, 0–1. */
export function ringProgress(s: TodayState): number {
  return Math.min(1, (s.portions1 + s.portions2) / (2 * s.capacity));
}

/** The partner's label: the viewer's own nickname for them, or their display name. */
export function partnerLabel(myNicknameForPartner: string | null | undefined, partnerDisplayName: string): string {
  const n = myNicknameForPartner?.trim();
  return n ? n : partnerDisplayName;
}
