/**
 * Message shapes, limits and close codes. PROTOCOL.md is the description for client authors; this file must
 * agree with it.
 */

export const PROTOCOL_VERSION = 1;

export const LIMITS = {
  maxFrameBytes: 4 * 1024 * 1024,
  maxChanges: 500,
  maxSeedChanges: 10_000,
  maxHistoryEntries: 1_000,
  maxBodyBytes: 64 * 1024,
  maxIdLength: 200,
  maxChangeIdLength: 100,
  maxPositionLength: 128,
  /** Records per page, per ack part and per changes message. */
  pageRecords: 500,
  /** About this many bytes of records per page, ack part or changes message (at least one record each). */
  pageBytes: 1024 * 1024,
} as const;

/**
 * Per-user storage caps, generous for one person's browser. A change that would go over one is rejected with
 * reason "quota". Tests lower them on one object to exercise them.
 */
export const QUOTAS = {
  /** Live and deleted records of each kind (tombstones count until pruned). */
  records: { space: 1_000, tab: 100_000, folder: 20_000, favourite: 10_000, saved: 50_000, setting: 1_000 } as Record<string, number>,
  historyRows: 500_000,
  /** remove-history markers (clear-history is a single row). */
  markers: 100_000,
  /** The whole SQLite database for the user. */
  databaseBytes: 1024 * 1024 * 1024,
  /** Remembered change ids, newest kept; older ones are dropped first (they are also dropped after 90 days). */
  appliedChanges: 500_000,
  /** Open sockets per user. A further connection closes the oldest one (code 4004) and is accepted. */
  sockets: 32,
};
export type Quotas = typeof QUOTAS;

/**
 * Changes per socket: a token bucket charged one token per change (one per entry for a history batch). A push
 * costs at most the whole bucket, so any allowed push can eventually go through. The seed that fills an empty
 * account is free. A push the bucket cannot cover gets error "rate_limited" and is not applied.
 */
export const PUSH_RATE = { capacity: 2_000, refillPerSecond: 20 };
export type PushRate = typeof PUSH_RATE;

/** Times from a device (lastActive, lastVisitedAt, a clear marker's before) are clamped to server time plus this. */
export const CLOCK_ALLOWANCE_MS = 5 * 60 * 1000;

export const DAY_MS = 24 * 60 * 60 * 1000;
/** Tombstones and remove-history markers are kept this long. */
export const RETENTION_MS = 90 * DAY_MS;
/** A socket is closed after this long; the client reconnects with a fresh token. */
export const MAX_SOCKET_MS = 60 * 60 * 1000;

export const CLOSE = {
  maxLife: 4001,
  accountDeleted: 4003,
  replaced: 4004,
  unsupportedProtocol: 4400,
  internal: 1011,
} as const;

export const KINDS = ["space", "tab", "folder", "favourite", "saved", "setting", "history", "marker"] as const;
export type Kind = (typeof KINDS)[number];
/** Kinds that hold ordinary field-merged records (everything except history and marker). */
export const RECORD_KINDS: readonly Kind[] = ["space", "tab", "folder", "favourite", "saved", "setting"];
export const SECTIONS = ["pinned", "today", "archive"] as const;
/**
 * The reserved `place.spaceId` of every tab in section "archive": the Archive is one list for the whole account,
 * not part of any Space. It is never a space record, cannot be created or deleted, and no Space delete touches it.
 */
export const ARCHIVE_SPACE_ID = "archive";
export type Section = (typeof SECTIONS)[number];

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
export type Body = { [key: string]: Json };

export interface Place {
  spaceId: string;
  section: Section;
  parentId: string | null;
  position: string;
}

export interface WireRecord {
  kind: Kind;
  id: string;
  seq: number;
  deleted: boolean;
  body: Body | null;
  fieldSeqs?: Record<string, number> | null;
}

export interface HistoryEntry {
  id: string;
  url: string;
  title: string | null;
  visits: number;
  lastVisitedAt: number;
}

export interface Change {
  changeId: string;
  kind: Kind;
  id: string;
  op: "set" | "delete" | "merge";
  create?: boolean;
  baseSeq?: number;
  fields?: Body;
  entries?: HistoryEntry[];
}

export type RejectReason = "invalid" | "too_large" | "loop" | "last_space" | "not_empty" | "quota" | "unknown_record";
export type IgnoreReason = "deleted" | "unchanged" | "cleared";

export interface ChangeResult {
  changeId: string;
  status: "applied" | "ignored" | "rejected";
  seq?: number;
  reason?: RejectReason | IgnoreReason;
  message?: string;
  overwrote?: string[];
  duplicate?: boolean;
}

export const REJECT_MESSAGES: Record<RejectReason, string> = {
  invalid: "This change is not valid.",
  too_large: "This item is too large to sync.",
  loop: "A folder can't be moved inside itself.",
  last_space: "The last Space can't be deleted.",
  not_empty: "This account already has data.",
  quota: "This account has reached its storage limit.",
  unknown_record: "This item is not on the server. Send it as a create.",
};

export class Rejection extends Error {
  constructor(
    readonly reason: RejectReason,
    message?: string,
  ) {
    super(message ?? REJECT_MESSAGES[reason]);
  }
}

// ---------------------------------------------------------------------------------------------------------
// Validation of client input. Anything that fails throws a Rejection("invalid", ...).

const ID_PATTERN = /^[^\u0000-\u001f\u007f]+$/;
const POSITION_PATTERN = /^[0-9A-Za-z]+$/;

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isValidId(value: unknown, max: number = LIMITS.maxIdLength): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= max && ID_PATTERN.test(value);
}

export function parsePlace(value: unknown): Place {
  if (!isPlainObject(value)) throw new Rejection("invalid", "place must be an object");
  const { spaceId, section, parentId, position } = value;
  if (!isValidId(spaceId)) throw new Rejection("invalid", "place.spaceId must be an id");
  if (typeof section !== "string" || !(SECTIONS as readonly string[]).includes(section)) {
    throw new Rejection("invalid", "place.section must be pinned, today or archive");
  }
  if (parentId !== null && !isValidId(parentId)) throw new Rejection("invalid", "place.parentId must be an id or null");
  if (
    typeof position !== "string" ||
    position.length === 0 ||
    position.length > LIMITS.maxPositionLength ||
    !POSITION_PATTERN.test(position)
  ) {
    throw new Rejection("invalid", "place.position must be 1 to 128 characters of 0-9A-Za-z");
  }
  return { spaceId, section: section as Section, parentId: parentId as string | null, position };
}

/** Checks the shape of one change. Kind-specific rules that need storage are checked in the store. */
export function parseChange(raw: unknown): Change {
  if (!isPlainObject(raw)) throw new Rejection("invalid", "change must be an object");
  const { changeId, kind, id, op, create, baseSeq, fields, entries } = raw;
  if (!isValidId(changeId, LIMITS.maxChangeIdLength)) throw new Rejection("invalid", "changeId must be 1 to 100 characters");
  if (typeof kind !== "string" || !(KINDS as readonly string[]).includes(kind)) throw new Rejection("invalid", "unknown kind");
  if (op !== "set" && op !== "delete" && op !== "merge") throw new Rejection("invalid", "op must be set, delete or merge");
  if (baseSeq !== undefined && (typeof baseSeq !== "number" || !Number.isInteger(baseSeq) || baseSeq < 0)) {
    throw new Rejection("invalid", "baseSeq must be a whole number");
  }
  if (create !== undefined && typeof create !== "boolean") throw new Rejection("invalid", "create must be true or false");

  if (kind === "history") {
    if (op !== "merge") throw new Rejection("invalid", "history is sent with op merge");
    if (!Array.isArray(entries)) throw new Rejection("invalid", "history batch needs entries");
    if (entries.length > LIMITS.maxHistoryEntries) throw new Rejection("too_large", "too many history entries");
    return { changeId, kind, id: changeId, op, entries: entries.map(parseHistoryEntry) };
  }
  if (op === "merge") throw new Rejection("invalid", "op merge is only for history");
  if (!isValidId(id)) throw new Rejection("invalid", "id must be 1 to 200 characters");

  if (kind === "marker") {
    if (op !== "set") throw new Rejection("invalid", "markers are sent with op set");
    if (id !== "clear-history" && !(id.startsWith("remove-history:") && id.length > "remove-history:".length)) {
      throw new Rejection("invalid", "marker id must be clear-history or remove-history:<id>");
    }
    if (!isPlainObject(fields) || typeof fields.before !== "number" || !Number.isFinite(fields.before)) {
      throw new Rejection("invalid", "marker needs a numeric before");
    }
    return { changeId, kind, id, op, baseSeq: baseSeq as number | undefined, fields: { before: fields.before } };
  }

  if (op === "set") {
    if (!isPlainObject(fields)) throw new Rejection("invalid", "set needs fields");
    if (kind === "tab" || kind === "folder") {
      if ("place" in fields) parsePlace(fields.place);
    }
    if (kind === "tab") {
      if ("page" in fields && fields.page !== null && !isPlainObject(fields.page)) throw new Rejection("invalid", "page must be an object");
      if ("lastActive" in fields && (typeof fields.lastActive !== "number" || !Number.isFinite(fields.lastActive))) {
        throw new Rejection("invalid", "lastActive must be a number");
      }
      if ("favouriteId" in fields && fields.favouriteId !== null && !isValidId(fields.favouriteId)) {
        throw new Rejection("invalid", "favouriteId must be an id or null");
      }
    }
    return {
      changeId,
      kind: kind as Kind,
      id,
      op,
      create: create === true,
      baseSeq: baseSeq as number | undefined,
      fields: fields as Body,
    };
  }
  return { changeId, kind: kind as Kind, id, op, baseSeq: baseSeq as number | undefined };
}

function parseHistoryEntry(raw: unknown): HistoryEntry {
  if (!isPlainObject(raw)) throw new Rejection("invalid", "history entry must be an object");
  const { id, url, title, visits, lastVisitedAt } = raw;
  if (!isValidId(id, 2048)) throw new Rejection("invalid", "history id must be 1 to 2048 characters");
  if (typeof url !== "string" || url.length === 0 || url.length > 8192) throw new Rejection("invalid", "history url must be a string");
  if (title !== undefined && title !== null && (typeof title !== "string" || title.length > 2048)) {
    throw new Rejection("invalid", "history title must be a string");
  }
  if (typeof visits !== "number" || !Number.isInteger(visits) || visits < 0 || visits > 1_000_000) {
    throw new Rejection("invalid", "visits must be a whole number, 0 or more");
  }
  if (typeof lastVisitedAt !== "number" || !Number.isFinite(lastVisitedAt)) throw new Rejection("invalid", "lastVisitedAt must be a number");
  return { id, url, title: (title as string | null | undefined) ?? null, visits, lastVisitedAt };
}
