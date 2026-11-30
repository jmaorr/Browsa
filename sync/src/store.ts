/**
 * The user's synced data in the Durable Object's SQLite database, and every merge rule.
 *
 * Everything here is synchronous and runs inside one Durable Object, so changes are applied strictly in the
 * order they arrive. Each accepted change (and each repair it causes) gets the next `seq`.
 *
 * Tables:
 *   meta             key/value: seq, horizon (highest seq ever pruned), epoch, nextPrune
 *   records          spaces, tabs, folders, favourites, saved sites, settings, and their tombstones.
 *                    `field_seqs` holds, per body field, the seq of the change that last wrote it.
 *                    `space_id`, `parent_id`, `section` and `favourite_id` copy references out of the body so
 *                    repairs can find children; a tombstone keeps its place so its children can be repaired.
 *   history          one row per normalised address, with totals
 *   markers          clear-history and remove-history:<id> markers
 *   applied_changes  every changeId (and history batch id) seen, with its result, for idempotent retries
 *   account_deleted  present only after account deletion; then every other table is gone
 */

import {
  type Body,
  type Change,
  type ChangeResult,
  type HistoryEntry,
  type Json,
  type Kind,
  type Place,
  type WireRecord,
  LIMITS,
  REJECT_MESSAGES,
  RECORD_KINDS,
  RETENTION_MS,
  Rejection,
  parseChange,
  parsePlace,
} from "./protocol";

type RecordRow = {
  kind: string;
  id: string;
  body: string | null;
  field_seqs: string | null;
  deleted: number;
  deleted_at: number | null;
  seq: number;
  space_id: string | null;
  parent_id: string | null;
  section: string | null;
  favourite_id: string | null;
};

type HistoryRow = {
  id: string;
  url: string;
  title: string | null;
  visit_count: number;
  last_visited_at: number;
  seq: number;
};

type MarkerRow = { id: string; before: number; seq: number; updated_at: number };

/** Records touched while applying a push: what to put in the ack, and which were written (to broadcast). */
export class Collector {
  readonly records = new Map<string, WireRecord>();
  readonly written = new Set<string>();

  note(record: WireRecord, written: boolean) {
    const key = `${record.kind}\u0000${record.id}`;
    const existing = this.records.get(key);
    if (!existing || existing.seq <= record.seq) this.records.set(key, record);
    if (written) this.written.add(key);
  }

  absorb(other: Collector) {
    for (const [key, record] of other.records) {
      this.note(record, other.written.has(key));
    }
  }

  /** Every touched record, in seq order. */
  all(): WireRecord[] {
    return [...this.records.values()].sort((a, b) => a.seq - b.seq);
  }

  /** Only the records this push wrote, in seq order. */
  writtenRecords(): WireRecord[] {
    return [...this.written].map((k) => this.records.get(k)!).sort((a, b) => a.seq - b.seq);
  }
}

export interface Page {
  records: WireRecord[];
  through: number;
  more: boolean;
}

const encoder = new TextEncoder();
const byteLength = (s: string) => encoder.encode(s).byteLength;

function jsonEqual(a: Json | undefined, b: Json | undefined): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

export class Store {
  private readonly sql: SqlStorage;

  constructor(private readonly storage: DurableObjectStorage) {
    this.sql = storage.sql;
  }

  // -------------------------------------------------------------------------------------------------------
  // Schema and meta

  /** Creates the tables if needed. Does nothing for a deleted account. */
  init() {
    if (this.isDeleted()) return;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS records (
        kind TEXT NOT NULL,
        id TEXT NOT NULL,
        body TEXT,
        field_seqs TEXT,
        deleted INTEGER NOT NULL DEFAULT 0,
        deleted_at INTEGER,
        seq INTEGER NOT NULL,
        space_id TEXT,
        parent_id TEXT,
        section TEXT,
        favourite_id TEXT,
        PRIMARY KEY (kind, id)
      );
      CREATE INDEX IF NOT EXISTS records_seq ON records (seq);
      CREATE INDEX IF NOT EXISTS records_space ON records (space_id);
      CREATE INDEX IF NOT EXISTS records_parent ON records (parent_id);
      CREATE INDEX IF NOT EXISTS records_favourite ON records (favourite_id);
      CREATE INDEX IF NOT EXISTS records_tombstones ON records (deleted, deleted_at);
      CREATE TABLE IF NOT EXISTS history (
        id TEXT PRIMARY KEY,
        url TEXT NOT NULL,
        title TEXT,
        visit_count INTEGER NOT NULL,
        last_visited_at INTEGER NOT NULL,
        seq INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS history_seq ON history (seq);
      CREATE INDEX IF NOT EXISTS history_time ON history (last_visited_at);
      CREATE TABLE IF NOT EXISTS markers (
        id TEXT PRIMARY KEY,
        before INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS markers_seq ON markers (seq);
      CREATE TABLE IF NOT EXISTS applied_changes (
        change_id TEXT PRIMARY KEY,
        result TEXT NOT NULL,
        applied_at INTEGER NOT NULL
      );
    `);
    if (this.getMeta("epoch") === null) this.setMeta("epoch", crypto.randomUUID());
  }

  isDeleted(): boolean {
    const table = this.sql
      .exec<{ n: number }>(`SELECT COUNT(*) AS n FROM sqlite_master WHERE type = 'table' AND name = 'account_deleted'`)
      .one();
    return table.n > 0;
  }

  /**
   * Marks the account deleted for good and removes everything else, in one transaction. Afterwards only the
   * `account_deleted` row remains, which is what makes every later connection and write fail.
   */
  markDeletedAndWipe(now: number) {
    this.storage.transactionSync(() => {
      this.sql.exec(`CREATE TABLE IF NOT EXISTS account_deleted (deleted_at INTEGER NOT NULL)`);
      if (this.sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM account_deleted`).one().n === 0) {
        this.sql.exec(`INSERT INTO account_deleted (deleted_at) VALUES (?)`, now);
      }
      for (const table of ["records", "history", "markers", "applied_changes", "meta"]) {
        this.sql.exec(`DROP TABLE IF EXISTS ${table}`);
      }
    });
  }

  private getMeta(key: string): string | null {
    const rows = this.sql.exec<{ value: string }>(`SELECT value FROM meta WHERE key = ?`, key).toArray();
    return rows.length ? rows[0].value : null;
  }

  private setMeta(key: string, value: string | number) {
    this.sql.exec(
      `INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value`,
      key,
      String(value),
    );
  }

  get seq(): number {
    return Number(this.getMeta("seq") ?? 0);
  }

  /** The highest seq whose record was pruned. A device whose lastSeq is lower may have missed a delete. */
  get horizon(): number {
    return Number(this.getMeta("horizon") ?? 0);
  }

  get epoch(): string {
    return this.getMeta("epoch")!;
  }

  get nextPrune(): number | null {
    const value = this.getMeta("nextPrune");
    return value === null ? null : Number(value);
  }

  set nextPrune(value: number) {
    this.setMeta("nextPrune", value);
  }

  private nextSeq(): number {
    const seq = this.seq + 1;
    this.setMeta("seq", seq);
    return seq;
  }

  // -------------------------------------------------------------------------------------------------------
  // Reading

  private getRow(kind: string, id: string): RecordRow | null {
    const rows = this.sql.exec<RecordRow>(`SELECT * FROM records WHERE kind = ? AND id = ?`, kind, id).toArray();
    return rows.length ? rows[0] : null;
  }

  private rowToWire(row: RecordRow): WireRecord {
    return {
      kind: row.kind as Kind,
      id: row.id,
      seq: row.seq,
      deleted: row.deleted === 1,
      body: row.deleted ? null : (JSON.parse(row.body ?? "{}") as Body),
      fieldSeqs: row.deleted ? null : (JSON.parse(row.field_seqs ?? "{}") as Record<string, number>),
    };
  }

  private historyToWire(row: HistoryRow): WireRecord {
    return {
      kind: "history",
      id: row.id,
      seq: row.seq,
      deleted: false,
      body: { url: row.url, title: row.title, visitCount: row.visit_count, lastVisitedAt: row.last_visited_at },
    };
  }

  private markerToWire(row: MarkerRow): WireRecord {
    return { kind: "marker", id: row.id, seq: row.seq, deleted: false, body: { before: row.before } };
  }

  /** The current state of one record, or null. For tests and for acks. */
  getRecord(kind: Kind, id: string): WireRecord | null {
    if (kind === "history") {
      const rows = this.sql.exec<HistoryRow>(`SELECT * FROM history WHERE id = ?`, id).toArray();
      return rows.length ? this.historyToWire(rows[0]) : null;
    }
    if (kind === "marker") {
      const rows = this.sql.exec<MarkerRow>(`SELECT * FROM markers WHERE id = ?`, id).toArray();
      return rows.length ? this.markerToWire(rows[0]) : null;
    }
    const row = this.getRow(kind, id);
    return row ? this.rowToWire(row) : null;
  }

  /** True when the account holds no ordinary records at all, live or deleted (history aside). */
  isEmpty(): boolean {
    return this.sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM records`).one().n === 0;
  }

  /** Records with seq greater than `after`, oldest first, one page. */
  page(after: number): Page {
    type Row = { kind: string; id: string; seq: number; deleted: number; body: string | null; field_seqs: string | null };
    const rows = this.sql
      .exec<Row>(
        `SELECT kind, id, seq, deleted, body, field_seqs FROM records WHERE seq > ?1
         UNION ALL
         SELECT 'history', id, seq, 0,
           json_object('url', url, 'title', title, 'visitCount', visit_count, 'lastVisitedAt', last_visited_at), NULL
           FROM history WHERE seq > ?1
         UNION ALL
         SELECT 'marker', id, seq, 0, json_object('before', before), NULL FROM markers WHERE seq > ?1
         ORDER BY seq
         LIMIT ?2`,
        after,
        LIMITS.pageRecords + 1,
      )
      .toArray();

    const records: WireRecord[] = [];
    let bytes = 0;
    let more = false;
    for (const row of rows) {
      if (records.length >= LIMITS.pageRecords || (records.length > 0 && bytes >= LIMITS.pageBytes)) {
        more = true;
        break;
      }
      const isRecord = row.kind !== "history" && row.kind !== "marker";
      records.push({
        kind: row.kind as Kind,
        id: row.id,
        seq: row.seq,
        deleted: row.deleted === 1,
        body: row.deleted ? null : (JSON.parse(row.body ?? "{}") as Body),
        ...(isRecord ? { fieldSeqs: row.deleted ? null : (JSON.parse(row.field_seqs ?? "{}") as Record<string, number>) } : {}),
      });
      bytes += (row.body?.length ?? 0) + (row.field_seqs?.length ?? 0) + row.id.length + 64;
    }
    return { records, through: more ? records[records.length - 1].seq : this.seq, more };
  }

  // -------------------------------------------------------------------------------------------------------
  // Writing records

  private writeRow(row: RecordRow, out: Collector) {
    this.sql.exec(
      `INSERT INTO records (kind, id, body, field_seqs, deleted, deleted_at, seq, space_id, parent_id, section, favourite_id)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (kind, id) DO UPDATE SET
         body = excluded.body, field_seqs = excluded.field_seqs, deleted = excluded.deleted,
         deleted_at = excluded.deleted_at, seq = excluded.seq, space_id = excluded.space_id,
         parent_id = excluded.parent_id, section = excluded.section, favourite_id = excluded.favourite_id`,
      row.kind,
      row.id,
      row.body,
      row.field_seqs,
      row.deleted,
      row.deleted_at,
      row.seq,
      row.space_id,
      row.parent_id,
      row.section,
      row.favourite_id,
    );
    out.note(this.rowToWire(row), true);
  }

  /** Builds a live row from a body, copying references into their columns. */
  private liveRow(kind: string, id: string, body: Body, fieldSeqs: Record<string, number>, seq: number): RecordRow {
    const place = (kind === "tab" || kind === "folder") && body.place ? (body.place as unknown as Place) : null;
    const favouriteId = kind === "tab" && typeof body.favouriteId === "string" ? body.favouriteId : null;
    const text = JSON.stringify(body);
    if (byteLength(text) > LIMITS.maxBodyBytes) throw new Rejection("too_large");
    return {
      kind,
      id,
      body: text,
      field_seqs: JSON.stringify(fieldSeqs),
      deleted: 0,
      deleted_at: null,
      seq,
      space_id: place?.spaceId ?? null,
      parent_id: place?.parentId ?? null,
      section: place?.section ?? null,
      favourite_id: favouriteId,
    };
  }

  /** Turns a record into a tombstone (keeping its place for repairs) with a new seq. */
  private tombstone(kind: string, id: string, existing: RecordRow | null, now: number, out: Collector): RecordRow {
    const row: RecordRow = {
      kind,
      id,
      body: null,
      field_seqs: null,
      deleted: 1,
      deleted_at: now,
      seq: this.nextSeq(),
      space_id: existing?.space_id ?? null,
      parent_id: existing?.parent_id ?? null,
      section: existing?.section ?? null,
      favourite_id: null,
    };
    this.writeRow(row, out);
    return row;
  }

  /** Writes a new value for one field of a live record as a server repair, with its own seq. */
  private repairField(row: RecordRow, field: string, value: Json, out: Collector) {
    const body = JSON.parse(row.body ?? "{}") as Body;
    const fieldSeqs = JSON.parse(row.field_seqs ?? "{}") as Record<string, number>;
    body[field] = value;
    const seq = this.nextSeq();
    fieldSeqs[field] = seq;
    this.writeRow(this.liveRow(row.kind, row.id, body, fieldSeqs, seq), out);
  }

  private liveChildren(parentId: string): RecordRow[] {
    return this.sql
      .exec<RecordRow>(
        `SELECT * FROM records WHERE parent_id = ? AND deleted = 0 AND kind IN ('tab', 'folder') ORDER BY seq`,
        parentId,
      )
      .toArray();
  }

  /**
   * Repairs a place before it is stored. Returns the place to store, or "delete" when its Space is deleted.
   * Throws a "loop" rejection when a folder would end up inside itself.
   */
  private resolvePlace(kind: string, id: string, requested: Place): Place | "delete" {
    const place = { ...requested };
    const seen = new Set<string>();
    while (place.parentId !== null) {
      if (seen.has(place.parentId)) break;
      seen.add(place.parentId);
      const parent = this.getRow("folder", place.parentId);
      if (!parent) break; // Not seen yet; it may arrive later.
      if (parent.deleted) {
        // Move up to the deleted folder's own parent, in its Space and section.
        place.parentId = parent.parent_id;
        if (parent.space_id) place.spaceId = parent.space_id;
        if (parent.section) place.section = parent.section as Place["section"];
        continue;
      }
      const parentPlace = JSON.parse(parent.body ?? "{}").place as Place | undefined;
      if (parentPlace) {
        place.spaceId = parentPlace.spaceId;
        place.section = parentPlace.section;
      }
      break;
    }

    if (kind === "folder" && place.parentId !== null) {
      // Walk up from the new parent; meeting this folder means a loop.
      let cursor: string | null = place.parentId;
      const visited = new Set<string>();
      while (cursor !== null && !visited.has(cursor)) {
        if (cursor === id) throw new Rejection("loop");
        visited.add(cursor);
        const row = this.getRow("folder", cursor);
        cursor = row && !row.deleted ? row.parent_id : null;
      }
    }

    const space = this.getRow("space", place.spaceId);
    if (space?.deleted) return "delete";
    return place;
  }

  /** After a folder changes Space or section, everything inside it follows. */
  private cascadeFolderPlace(folderId: string, spaceId: string, section: string, out: Collector) {
    const queue = [folderId];
    const visited = new Set<string>();
    while (queue.length) {
      const parentId = queue.shift()!;
      if (visited.has(parentId)) continue;
      visited.add(parentId);
      for (const child of this.liveChildren(parentId)) {
        const body = JSON.parse(child.body ?? "{}") as Body;
        const place = body.place as unknown as Place | undefined;
        if (place && (place.spaceId !== spaceId || place.section !== section)) {
          this.repairField(child, "place", { ...place, spaceId, section } as unknown as Json, out);
        }
        if (child.kind === "folder") queue.push(child.id);
      }
    }
  }

  private applySet(change: Change, now: number, out: Collector): ChangeResult {
    const { kind, id } = change;
    const fields = change.fields ?? {};
    const existing = this.getRow(kind, id);
    const reviving = existing?.deleted === 1;

    if (reviving && !change.create) {
      out.note(this.rowToWire(existing!), false);
      return { changeId: change.changeId, status: "ignored", reason: "deleted" };
    }
    const creating = !existing || reviving;
    if (creating && (kind === "tab" || kind === "folder") && !("place" in fields)) {
      throw new Rejection("invalid", "place is required when creating a tab or folder");
    }
    if (kind === "setting" && Object.keys(fields).some((k) => k !== "value")) {
      throw new Rejection("invalid", "a setting has only a value");
    }

    const oldBody: Body = creating ? {} : (JSON.parse(existing!.body ?? "{}") as Body);
    const oldSeqs: Record<string, number> = creating ? {} : JSON.parse(existing!.field_seqs ?? "{}");
    const body: Body = { ...oldBody };
    const changed: string[] = [];

    for (const [field, value] of Object.entries(fields)) {
      if (kind === "tab" && field === "lastActive") {
        // The later time wins, whatever the arrival order.
        if (typeof oldBody.lastActive === "number" && oldBody.lastActive >= (value as number)) continue;
      }
      if (!creating && jsonEqual(oldBody[field], value)) continue;
      body[field] = value;
      changed.push(field);
    }

    let oldPlace: Place | null = null;
    if ((kind === "tab" || kind === "folder") && changed.includes("place")) {
      oldPlace = (oldBody.place as unknown as Place) ?? null;
      const resolved = this.resolvePlace(kind, id, parsePlace(body.place));
      if (resolved === "delete") {
        // Placed in a deleted Space: the record goes with the Space.
        const row = this.tombstone(kind, id, existing, now, out);
        return { changeId: change.changeId, status: "applied", seq: row.seq };
      }
      body.place = resolved as unknown as Json;
      // The repaired place may turn out to be where the record already is.
      if (!creating && jsonEqual(oldBody.place, body.place)) changed.splice(changed.indexOf("place"), 1);
    }

    if (!creating && changed.length === 0) {
      out.note(this.rowToWire(existing!), false);
      return { changeId: change.changeId, status: "ignored", reason: "unchanged" };
    }

    const seq = this.nextSeq();
    const fieldSeqs = { ...oldSeqs };
    for (const field of changed) fieldSeqs[field] = seq;
    this.writeRow(this.liveRow(kind, id, body, fieldSeqs, seq), out);

    const result: ChangeResult = { changeId: change.changeId, status: "applied", seq };
    if (!creating && change.baseSeq !== undefined) {
      result.overwrote = changed.filter((f) => (oldSeqs[f] ?? 0) > change.baseSeq!);
    }

    if (kind === "folder" && !creating && oldPlace) {
      const newPlace = body.place as unknown as Place;
      if (oldPlace.spaceId !== newPlace.spaceId || oldPlace.section !== newPlace.section) {
        this.cascadeFolderPlace(id, newPlace.spaceId, newPlace.section, out);
      }
    }
    return result;
  }

  private applyDelete(change: Change, now: number, out: Collector): ChangeResult {
    const { kind, id } = change;
    const existing = this.getRow(kind, id);
    if (existing?.deleted) {
      out.note(this.rowToWire(existing), false);
      return { changeId: change.changeId, status: "ignored", reason: "unchanged" };
    }

    if (kind === "space" && existing) {
      const live = this.sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM records WHERE kind = 'space' AND deleted = 0`).one().n;
      if (live <= 1) {
        out.note(this.rowToWire(existing), false);
        throw new Rejection("last_space");
      }
    }

    const row = this.tombstone(kind, id, existing, now, out);

    if (kind === "space") {
      const victims = this.sql
        .exec<RecordRow>(`SELECT * FROM records WHERE space_id = ? AND deleted = 0 AND kind IN ('tab', 'folder') ORDER BY seq`, id)
        .toArray();
      for (const victim of victims) this.tombstone(victim.kind, victim.id, victim, now, out);
    } else if (kind === "folder") {
      for (const child of this.liveChildren(id)) {
        const place = (JSON.parse(child.body ?? "{}") as Body).place as unknown as Place | undefined;
        if (!place) continue;
        this.repairField(
          child,
          "place",
          {
            ...place,
            parentId: row.parent_id,
            spaceId: row.space_id ?? place.spaceId,
            section: (row.section as Place["section"]) ?? place.section,
          } as unknown as Json,
          out,
        );
      }
    } else if (kind === "favourite") {
      const owners = this.sql
        .exec<RecordRow>(`SELECT * FROM records WHERE kind = 'tab' AND favourite_id = ? AND deleted = 0 ORDER BY seq`, id)
        .toArray();
      for (const tab of owners) this.repairField(tab, "favouriteId", null, out);
    }
    return { changeId: change.changeId, status: "applied", seq: row.seq };
  }

  // -------------------------------------------------------------------------------------------------------
  // History and markers

  private markerBefore(id: string): number | null {
    const rows = this.sql.exec<{ before: number }>(`SELECT before FROM markers WHERE id = ?`, id).toArray();
    return rows.length ? rows[0].before : null;
  }

  private applyMarker(change: Change, now: number, out: Collector): ChangeResult {
    const before = change.fields!.before as number;
    const current = this.markerBefore(change.id);
    if (current !== null && current >= before) {
      out.note(this.getRecord("marker", change.id)!, false);
      return { changeId: change.changeId, status: "ignored", reason: "unchanged" };
    }
    const seq = this.nextSeq();
    this.sql.exec(
      `INSERT INTO markers (id, before, seq, updated_at) VALUES (?, ?, ?, ?)
       ON CONFLICT (id) DO UPDATE SET before = excluded.before, seq = excluded.seq, updated_at = excluded.updated_at`,
      change.id,
      before,
      seq,
      now,
    );
    // Rows covered by the marker are removed outright; every device applies the marker to its own copy.
    if (change.id === "clear-history") {
      this.sql.exec(`DELETE FROM history WHERE last_visited_at <= ?`, before);
    } else {
      this.sql.exec(`DELETE FROM history WHERE id = ? AND last_visited_at <= ?`, change.id.slice("remove-history:".length), before);
    }
    out.note(this.getRecord("marker", change.id)!, true);
    return { changeId: change.changeId, status: "applied", seq };
  }

  private applyHistory(change: Change, out: Collector): ChangeResult {
    const clearBefore = this.markerBefore("clear-history") ?? -Infinity;
    let lastSeq = 0;
    let cleared = 0;
    for (const entry of change.entries as HistoryEntry[]) {
      const removeBefore = this.markerBefore(`remove-history:${entry.id}`) ?? -Infinity;
      if (entry.lastVisitedAt <= Math.max(clearBefore, removeBefore)) {
        cleared++;
        continue;
      }
      const rows = this.sql.exec<HistoryRow>(`SELECT * FROM history WHERE id = ?`, entry.id).toArray();
      const row = rows[0];
      let next: HistoryRow;
      if (!row) {
        next = { id: entry.id, url: entry.url, title: entry.title, visit_count: entry.visits, last_visited_at: entry.lastVisitedAt, seq: 0 };
      } else {
        const later = entry.lastVisitedAt > row.last_visited_at;
        if (!later && entry.visits === 0) continue;
        next = {
          ...row,
          visit_count: row.visit_count + entry.visits,
          last_visited_at: later ? entry.lastVisitedAt : row.last_visited_at,
          url: later ? entry.url : row.url,
          title: later && entry.title !== null ? entry.title : row.title,
        };
      }
      next.seq = this.nextSeq();
      lastSeq = next.seq;
      this.sql.exec(
        `INSERT INTO history (id, url, title, visit_count, last_visited_at, seq) VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT (id) DO UPDATE SET url = excluded.url, title = excluded.title, visit_count = excluded.visit_count,
           last_visited_at = excluded.last_visited_at, seq = excluded.seq`,
        next.id,
        next.url,
        next.title,
        next.visit_count,
        next.last_visited_at,
        next.seq,
      );
      out.note(this.historyToWire(next), true);
    }
    if (lastSeq === 0) {
      const all = (change.entries as HistoryEntry[]).length;
      return { changeId: change.changeId, status: "ignored", reason: all > 0 && cleared === all ? "cleared" : "unchanged" };
    }
    return { changeId: change.changeId, status: "applied", seq: lastSeq };
  }

  // -------------------------------------------------------------------------------------------------------
  // Pushes

  private applyOne(change: Change, now: number, out: Collector): ChangeResult {
    if (change.kind === "history") return this.applyHistory(change, out);
    if (change.kind === "marker") return this.applyMarker(change, now, out);
    if (!RECORD_KINDS.includes(change.kind)) throw new Rejection("invalid", "unknown kind");
    if (change.op === "delete") return this.applyDelete(change, now, out);
    return this.applySet(change, now, out);
  }

  private previousResult(changeId: string): ChangeResult | null {
    const rows = this.sql.exec<{ result: string }>(`SELECT result FROM applied_changes WHERE change_id = ?`, changeId).toArray();
    return rows.length ? ({ ...(JSON.parse(rows[0].result) as ChangeResult), duplicate: true } as ChangeResult) : null;
  }

  private remember(result: ChangeResult, now: number) {
    this.sql.exec(
      `INSERT OR IGNORE INTO applied_changes (change_id, result, applied_at) VALUES (?, ?, ?)`,
      result.changeId,
      JSON.stringify(result),
      now,
    );
  }

  private rejected(changeId: string, error: unknown): ChangeResult {
    if (error instanceof Rejection) {
      return { changeId, status: "rejected", reason: error.reason, message: error.message };
    }
    throw error;
  }

  private noteCurrent(raw: unknown, out: Collector) {
    if (typeof raw !== "object" || raw === null) return;
    const { kind, id } = raw as { kind?: unknown; id?: unknown };
    if (typeof kind !== "string" || typeof id !== "string" || kind === "history") return;
    if (!(RECORD_KINDS as readonly string[]).includes(kind) && kind !== "marker") return;
    const current = this.getRecord(kind as Kind, id);
    if (current) out.note(current, false);
  }

  /**
   * Applies a push. Each change is applied in its own transaction, in order; one failing does not stop the
   * others. Returns one result per change, and every record touched.
   */
  applyPush(rawChanges: unknown[], now: number): { results: ChangeResult[]; out: Collector } {
    const out = new Collector();
    const results: ChangeResult[] = [];
    for (const raw of rawChanges) {
      const changeId = typeof (raw as { changeId?: unknown })?.changeId === "string" ? (raw as { changeId: string }).changeId : "";
      const previous = changeId ? this.previousResult(changeId) : null;
      if (previous) {
        results.push(previous);
        this.noteCurrent(raw, out);
        continue;
      }
      const local = new Collector();
      let result: ChangeResult;
      try {
        const change = parseChange(raw);
        result = this.storage.transactionSync(() => this.applyOne(change, now, local));
        out.absorb(local);
      } catch (error) {
        result = this.rejected(changeId, error);
        this.noteCurrent(raw, out);
      }
      if (changeId) this.remember(result, now);
      results.push(result);
    }
    return { results, out };
  }

  /**
   * Applies a seed: the whole state of a device, for an account that must still be empty. All or nothing.
   * `accepted` is false when the account was not empty (every result is then "not_empty").
   */
  applySeed(rawChanges: unknown[], now: number): { results: ChangeResult[]; out: Collector; accepted: boolean } {
    const out = new Collector();
    const ids = rawChanges.map((raw) =>
      typeof (raw as { changeId?: unknown })?.changeId === "string" ? (raw as { changeId: string }).changeId : "",
    );

    // A seed whose first change was already seen is a retry: answer with the original results.
    const first = ids[0] ? this.previousResult(ids[0]) : null;
    if (first) {
      const results = ids.map(
        (id) =>
          this.previousResult(id) ?? { changeId: id, status: "rejected" as const, reason: "invalid" as const, message: "Unknown change in a repeated seed." },
      );
      for (const raw of rawChanges) this.noteCurrent(raw, out);
      return { results, out, accepted: results.every((r) => r.status !== "rejected") };
    }

    const reject = (reason: "not_empty" | "invalid", message: string, except?: ChangeResult) =>
      ids.map((id, i) => (except && i === ids.indexOf(except.changeId) ? except : { changeId: id, status: "rejected" as const, reason, message }));

    let results: ChangeResult[];
    let accepted = false;
    if (!this.isEmpty()) {
      results = reject("not_empty", REJECT_MESSAGES.not_empty);
    } else {
      const local = new Collector();
      try {
        results = this.storage.transactionSync(() => {
          const applied: ChangeResult[] = [];
          for (const raw of rawChanges) {
            let change: Change;
            try {
              change = parseChange(raw);
              if (change.kind === "history" || change.kind === "marker") throw new Rejection("invalid", "a seed holds no history or markers");
            } catch (error) {
              throw new SeedFailure(this.rejected(ids[applied.length], error));
            }
            try {
              applied.push(this.applyOne(change, now, local));
            } catch (error) {
              throw new SeedFailure(this.rejected(change.changeId, error));
            }
          }
          return applied;
        });
        out.absorb(local);
        accepted = true;
      } catch (error) {
        if (!(error instanceof SeedFailure)) throw error;
        results = reject("invalid", `The seed was refused because change ${error.result.changeId} was refused.`, error.result);
      }
    }
    for (const result of results) if (result.changeId) this.remember(result, now);
    return { results, out, accepted };
  }

  // -------------------------------------------------------------------------------------------------------
  // Retention

  /** Removes tombstones, remove-history markers and remembered change ids older than 90 days. */
  prune(now: number): { removed: number; horizon: number } {
    const cutoff = now - RETENTION_MS;
    return this.storage.transactionSync(() => {
      const tombstones = this.sql
        .exec<{ n: number; top: number | null }>(
          `SELECT COUNT(*) AS n, MAX(seq) AS top FROM records WHERE deleted = 1 AND deleted_at < ?`,
          cutoff,
        )
        .one();
      const markers = this.sql
        .exec<{ n: number; top: number | null }>(
          `SELECT COUNT(*) AS n, MAX(seq) AS top FROM markers WHERE id LIKE 'remove-history:%' AND updated_at < ?`,
          cutoff,
        )
        .one();
      this.sql.exec(`DELETE FROM records WHERE deleted = 1 AND deleted_at < ?`, cutoff);
      this.sql.exec(`DELETE FROM markers WHERE id LIKE 'remove-history:%' AND updated_at < ?`, cutoff);
      this.sql.exec(`DELETE FROM applied_changes WHERE applied_at < ?`, cutoff);
      const horizon = Math.max(this.horizon, tombstones.top ?? 0, markers.top ?? 0);
      this.setMeta("horizon", horizon);
      return { removed: tombstones.n + markers.n, horizon };
    });
  }
}

class SeedFailure extends Error {
  constructor(readonly result: ChangeResult) {
    super("seed refused");
  }
}
