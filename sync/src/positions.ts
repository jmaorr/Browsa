/**
 * Position strings for ordering, as clients make them: the "fractional indexing" scheme (base 62 digits
 * 0-9A-Za-z, an integer part whose first character gives its length, then an optional fraction with no
 * trailing zero). Compared byte by byte.
 *
 * The server only makes positions when it repairs something (moving a deleted folder's children to where the
 * folder was). It makes valid fractional-indexing keys when its bounds are valid keys, so a client library
 * that validates keys can keep working from them. If a client sent a position that is not a valid key, the
 * server falls back to a plain "any string strictly between" rule.
 *
 * This is an independent implementation of the published algorithm (David Greenspan, "Implementing
 * Fractional Indexing"), written for this server.
 */

export const DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const ZERO = DIGITS[0];
const LAST = DIGITS[DIGITS.length - 1];
const SMALLEST_INTEGER = "A" + ZERO.repeat(26);

function midpoint(a: string, b: string | null): string {
  if (b !== null && a >= b) throw new Error("midpoint: a >= b");
  if (a.endsWith(ZERO) || (b !== null && b.endsWith(ZERO))) throw new Error("midpoint: trailing zero");
  if (b !== null) {
    let n = 0;
    while ((a[n] ?? ZERO) === b[n]) n++;
    if (n > 0) return b.slice(0, n) + midpoint(a.slice(n), b.slice(n));
  }
  const digitA = a ? DIGITS.indexOf(a[0]) : 0;
  const digitB = b !== null ? DIGITS.indexOf(b[0]) : DIGITS.length;
  if (digitB - digitA > 1) return DIGITS[Math.round((digitA + digitB) / 2)];
  if (b !== null && b.length > 1) return b.slice(0, 1);
  return DIGITS[digitA] + midpoint(a.slice(1), null);
}

function integerLength(head: string): number {
  if (head >= "a" && head <= "z") return head.charCodeAt(0) - 97 + 2;
  if (head >= "A" && head <= "Z") return 90 - head.charCodeAt(0) + 2;
  throw new Error("invalid head");
}

function integerPart(key: string): string {
  const length = integerLength(key[0]);
  if (length > key.length) throw new Error("integer part too short");
  return key.slice(0, length);
}

/** True when `key` is a valid fractional-indexing key over DIGITS. */
export function isValidKey(key: string): boolean {
  try {
    if (key === SMALLEST_INTEGER) return false;
    for (const c of key) if (!DIGITS.includes(c)) return false;
    const integer = integerPart(key);
    return !key.slice(integer.length).endsWith(ZERO);
  } catch {
    return false;
  }
}

function incrementInteger(x: string): string | null {
  const [head, ...digits] = x.split("");
  let carry = true;
  for (let i = digits.length - 1; carry && i >= 0; i--) {
    const d = DIGITS.indexOf(digits[i]) + 1;
    if (d === DIGITS.length) digits[i] = ZERO;
    else {
      digits[i] = DIGITS[d];
      carry = false;
    }
  }
  if (!carry) return head + digits.join("");
  if (head === "Z") return "a" + ZERO;
  if (head === "z") return null;
  const next = String.fromCharCode(head.charCodeAt(0) + 1);
  if (next > "a") digits.push(ZERO);
  else digits.pop();
  return next + digits.join("");
}

function decrementInteger(x: string): string | null {
  const [head, ...digits] = x.split("");
  let borrow = true;
  for (let i = digits.length - 1; borrow && i >= 0; i--) {
    const d = DIGITS.indexOf(digits[i]) - 1;
    if (d === -1) digits[i] = LAST;
    else {
      digits[i] = DIGITS[d];
      borrow = false;
    }
  }
  if (!borrow) return head + digits.join("");
  if (head === "a") return "Z" + LAST;
  if (head === "A") return null;
  const next = String.fromCharCode(head.charCodeAt(0) - 1);
  if (next < "Z") digits.push(LAST);
  else digits.pop();
  return next + digits.join("");
}

/** A valid key strictly between two valid keys (either may be null for "no bound"). */
function keyBetween(a: string | null, b: string | null): string {
  if (a !== null && b !== null && a >= b) throw new Error("keyBetween: a >= b");
  if (a === null) {
    if (b === null) return "a" + ZERO;
    const ib = integerPart(b);
    const fb = b.slice(ib.length);
    if (ib === SMALLEST_INTEGER) return ib + midpoint("", fb);
    if (ib < b) return ib;
    const lower = decrementInteger(ib);
    if (lower === null) throw new Error("cannot go lower");
    return lower;
  }
  const ia = integerPart(a);
  const fa = a.slice(ia.length);
  if (b === null) {
    const higher = incrementInteger(ia);
    return higher === null ? ia + midpoint(fa, null) : higher;
  }
  const ib = integerPart(b);
  const fb = b.slice(ib.length);
  if (ia === ib) return ia + midpoint(fa, fb);
  const higher = incrementInteger(ia);
  if (higher === null) throw new Error("cannot go higher");
  return higher < b ? higher : ia + midpoint(fa, null);
}

/** Any string over DIGITS strictly between `lo` and `hi` (hi null: no upper bound), or null if none exists. */
function plainBetween(lo: string, hi: string | null): string | null {
  let out = "";
  let upper = hi;
  for (let i = 0; i < 512; i++) {
    const l = i < lo.length ? DIGITS.indexOf(lo[i]) : -1;
    const h = upper === null ? DIGITS.length : i < upper.length ? DIGITS.indexOf(upper[i]) : -1;
    if (h === -1) return null; // our prefix already equals the upper bound
    if (l === -1) {
      if (h > 0) return out + DIGITS[Math.floor(h / 2)];
      out += ZERO;
      continue;
    }
    if (h - l > 1) return out + DIGITS[Math.floor((l + h) / 2)];
    if (h < l) return null;
    out += DIGITS[l];
    if (h - l === 1) upper = null;
  }
  return null;
}

function between(lo: string, hi: string | null): string | null {
  if (isValidKey(lo) && (hi === null || isValidKey(hi)) && (hi === null || lo < hi)) {
    try {
      return keyBetween(lo, hi);
    } catch {
      // Fall through to the plain rule.
    }
  }
  return plainBetween(lo, hi);
}

/**
 * `n` ascending positions strictly between `lo` and `hi`, balanced so they stay short. Returns null if they
 * cannot be made (bounds out of order, or too long).
 */
export function positionsBetween(lo: string, hi: string | null, n: number, maxLength = 128): string[] | null {
  if (n === 0) return [];
  const mid = between(lo, hi);
  if (mid === null || mid.length > maxLength) return null;
  const left = Math.floor((n - 1) / 2);
  const before = positionsBetween(lo, mid, left, maxLength);
  const after = positionsBetween(mid, hi, n - 1 - left, maxLength);
  if (before === null || after === null) return null;
  return [...before, mid, ...after];
}
