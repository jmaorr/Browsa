import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import type { UserSync } from "../src/user-sync";
import { DAY_MS, MAX_SOCKET_MS } from "../src/protocol";
import { add, del, Device, deviceWithSpace, place, set, uid, uniqueUser } from "./helpers";

const open: Device[] = [];
async function connect(name: string, user: string) {
  const device = await Device.connect(name, user);
  open.push(device);
  return device;
}
afterEach(() => {
  for (const d of open.splice(0)) d.close();
});

/** Two live devices on one account, with one Space. */
async function twoDevices() {
  const user = uniqueUser();
  const { device: a, spaceId } = await deviceWithSpace("A", user);
  open.push(a);
  const b = await connect("B", user);
  await b.sync();
  return { user, a, b, spaceId };
}

function stub(user: string) {
  return env.SYNC.getByName(user);
}

describe("field-level last writer wins", () => {
  it("keeps concurrent edits to different fields of one record", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today"), page: { url: "https://a.test/", title: "A" } })]);
    await b.changes();

    const base = b.get("tab", tab)!.seq;
    const ackA = await a.push([add("tab", tab, { page: { url: "https://a.test/2", title: "A2" } }, { baseSeq: base })]);
    const ackB = await b.push([add("tab", tab, { customTitle: "Mine" }, { baseSeq: base })]);
    expect(ackA.results[0].status).toBe("applied");
    expect(ackB.results[0].status).toBe("applied");
    expect(ackB.results[0].overwrote).toEqual([]);
    await a.changes();

    expect(a.get("tab", tab)!.body).toEqual({
      place: place(spaceId, "a0", "today"),
      page: { url: "https://a.test/2", title: "A2" },
      customTitle: "Mine",
    });
    expect(a.snapshot()).toEqual(b.snapshot());
    expect(a.lastSeq).toBe(b.lastSeq);
  });

  it("lets the later arrival win the same field, whole, and reports what it overwrote", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today"), page: { url: "https://x.test/", title: "X" } })]);
    await b.changes();
    const base = b.get("tab", tab)!.seq;

    await a.push([add("tab", tab, { page: { url: "https://from-a.test/", title: "From A" } }, { baseSeq: base })]);
    // B has not seen A's edit yet when it makes its own.
    const ackB = await b.push([add("tab", tab, { page: { url: "https://from-b.test/", title: "From B" } }, { baseSeq: base })]);
    expect(ackB.results[0].overwrote).toEqual(["page"]);
    await a.changes();
    await b.changes().catch(() => undefined);

    for (const d of [a, b]) {
      expect(d.get("tab", tab)!.body.page).toEqual({ url: "https://from-b.test/", title: "From B" });
      expect(d.get("tab", tab)!.fieldSeqs.page).toBe(ackB.results[0].seq);
    }
    expect(a.snapshot()).toEqual(b.snapshot());
  });

  it("merges lastActive as the later time, whatever the arrival order", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today"), lastActive: 1000 })]);
    await a.push([add("tab", tab, { lastActive: 5000 })]);
    const late = await b.push([add("tab", tab, { lastActive: 3000 })]);
    expect(late.results[0]).toMatchObject({ status: "ignored", reason: "unchanged" });
    expect(late.records[0].body.lastActive).toBe(5000);
  });

  it("keeps fields it does not know about", async () => {
    const { a, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today"), futureThing: { x: 1 } })]);
    const ack = await a.push([add("tab", tab, { customTitle: "Old app edit" })]);
    expect(ack.records[0].body.futureThing).toEqual({ x: 1 });
  });
});

describe("deletes", () => {
  it("drops an edit to a deleted record and tells the editor", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") })]);
    await b.changes();

    await a.push([del("tab", tab)]);
    const ackB = await b.push([set("tab", tab, { customTitle: "too late" })]);
    expect(ackB.results[0]).toMatchObject({ status: "ignored", reason: "deleted" });
    expect(ackB.records).toEqual([expect.objectContaining({ kind: "tab", id: tab, deleted: true, body: null })]);
    expect(await a.quiet()).toBe(true); // nothing was written, so nothing to broadcast
    expect(b.get("tab", tab)!.deleted).toBe(true);
  });

  it("revives a deleted record only from a create carrying the whole record", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today"), page: { url: "https://r.test/", title: "R" } })]);
    const deleted = await a.push([del("tab", tab)]);
    const revived = await a.push([
      add("tab", tab, { place: place(spaceId, "a1", "today"), page: { url: "https://r.test/", title: "R" } }, { create: true }),
    ]);
    expect(revived.results[0].status).toBe("applied");
    expect(revived.results[0].seq).toBeGreaterThan(deleted.results[0].seq);
    expect(revived.records[0]).toMatchObject({ deleted: false, body: { place: place(spaceId, "a1", "today") } });

    await b.changes();
    await b.changes();
    await b.changes();
    expect(b.get("tab", tab)!.deleted).toBe(false);
  });

  it("refuses to delete the last Space when two devices each delete a different one", async () => {
    const user = uniqueUser();
    const { device: a, spaceId: s1 } = await deviceWithSpace("A", user, "Home");
    open.push(a);
    const s2 = uid("space");
    await a.push([add("space", s2, { name: "Work" })]);
    const b = await connect("B", user);
    await b.sync();

    const otherSpace = uid("space-later");
    const ackA = await a.push([del("space", s1)]);
    const ackB = await b.push([del("space", s2), add("space", otherSpace, { name: "Still applied" })]);

    expect(ackA.results[0].status).toBe("applied");
    expect(ackB.results[0]).toMatchObject({
      status: "rejected",
      reason: "last_space",
      message: "The last Space can't be deleted.",
    });
    expect(ackB.results[1].status).toBe("applied");
    expect(ackB.records.find((r: any) => r.id === s2)).toMatchObject({ deleted: false });

    const c = await connect("C", user);
    await c.sync();
    expect(c.get("space", s2)!.deleted).toBe(false);
    expect(c.get("space", s1)!.deleted).toBe(true);
  });
});

describe("placement", () => {
  it("moves a tab between sections as one value, never mixing two moves", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "pinned") })]);
    await b.changes();

    await a.push([add("tab", tab, { place: place(spaceId, "b0", "today") })]); // A moves it to Today
    await b.push([add("tab", tab, { place: place(spaceId, "a5", "pinned") })]); // B reorders it in Pinned
    await a.changes();
    await b.changes();
    for (const d of [a, b]) expect(d.get("tab", tab)!.body.place).toEqual(place(spaceId, "a5", "pinned"));
  });

  it("reorders by changing one record", async () => {
    const { a, b, spaceId } = await twoDevices();
    const [t1, t2, t3] = [uid("t"), uid("t"), uid("t")];
    await a.push([
      add("tab", t1, { place: place(spaceId, "a0") }),
      add("tab", t2, { place: place(spaceId, "a1") }),
      add("tab", t3, { place: place(spaceId, "a2") }),
    ]);
    await b.changes();
    const ack = await a.push([add("tab", t3, { place: place(spaceId, "Zz") })]); // before a0
    expect(ack.records).toHaveLength(1);
    const msg = await b.changes();
    expect(msg.records.map((r: any) => r.id)).toEqual([t3]);
    const order = [t1, t2, t3].sort((x, y) => {
      const px = b.get("tab", x)!.body.place.position;
      const py = b.get("tab", y)!.body.place.position;
      return px < py ? -1 : px > py ? 1 : x < y ? -1 : 1;
    });
    expect(order).toEqual([t3, t1, t2]);
  });

  it("rejects a folder move that would make a loop", async () => {
    const { a, spaceId } = await twoDevices();
    const [outer, inner] = [uid("folder"), uid("folder")];
    await a.push([
      add("folder", outer, { name: "Outer", place: place(spaceId, "a0") }),
      add("folder", inner, { name: "Inner", place: place(spaceId, "a0", "pinned", outer) }),
    ]);
    const ack = await a.push([
      add("folder", outer, { place: place(spaceId, "a0", "pinned", inner) }),
      add("folder", outer, { place: place(spaceId, "a0", "pinned", outer) }),
      add("folder", outer, { name: "Renamed" }),
    ]);
    expect(ack.results[0]).toMatchObject({ status: "rejected", reason: "loop", message: "A folder can't be moved inside itself." });
    expect(ack.results[1]).toMatchObject({ status: "rejected", reason: "loop" });
    expect(ack.results[2].status).toBe("applied");
    const outerNow = ack.records.find((r: any) => r.id === outer);
    expect(outerNow.body.place.parentId).toBeNull();
  });

  it("keeps a folder's contents in the folder's Space under concurrent moves, in either order", async () => {
    for (const order of ["folder-first", "tab-first"] as const) {
      const { a, b, spaceId: s1 } = await twoDevices();
      const s2 = uid("space");
      const folder = uid("folder");
      const tab = uid("tab");
      await a.push([
        add("space", s2, { name: "Second" }),
        add("folder", folder, { name: "F", place: place(s1, "a0") }),
        add("tab", tab, { place: place(s1, "a1") }),
      ]);
      await b.changes();

      const moveFolder = () => a.push([add("folder", folder, { place: place(s2, "a0", "archive") })]);
      const moveTab = () => b.push([add("tab", tab, { place: place(s1, "a0", "pinned", folder) })]);
      if (order === "folder-first") {
        await moveFolder();
        await moveTab();
      } else {
        await moveTab();
        await moveFolder();
      }
      await new Promise((r) => setTimeout(r, 100));

      const c = await connect("C", a.user);
      await c.sync();
      for (const d of [a, b, c]) {
        expect(d.get("tab", tab)!.body.place, `${order} on ${d.name}`).toEqual(place(s2, "a0", "archive", folder));
      }
      expect(a.snapshot()).toEqual(c.snapshot());
      expect(b.snapshot()).toEqual(c.snapshot());
    }
  });

  it("moves a tab placed in a deleted folder to that folder's parent", async () => {
    const { a, b, spaceId } = await twoDevices();
    const [outer, inner, tab] = [uid("folder"), uid("folder"), uid("tab")];
    await a.push([
      add("folder", outer, { place: place(spaceId, "a0") }),
      add("folder", inner, { place: place(spaceId, "a0", "pinned", outer) }),
    ]);
    await b.changes();
    await a.push([del("folder", inner)]);
    const ack = await b.push([add("tab", tab, { place: place(spaceId, "a3", "pinned", inner) })]); // B hadn't heard
    expect(ack.records.find((r: any) => r.id === tab).body.place).toEqual(place(spaceId, "a3", "pinned", outer));
  });
});

describe("repairs", () => {
  it("deleting a Space deletes its tabs and folders on every device", async () => {
    const { a, b, spaceId: home } = await twoDevices();
    const work = uid("space");
    const [folder, t1, t2, keep] = [uid("folder"), uid("tab"), uid("tab"), uid("tab")];
    await a.push([
      add("space", work, { name: "Work" }),
      add("folder", folder, { place: place(work, "a0") }),
      add("tab", t1, { place: place(work, "a0", "pinned", folder) }),
      add("tab", t2, { place: place(work, "a1", "today") }),
      add("tab", keep, { place: place(home, "a0", "today") }),
    ]);
    await b.changes();

    const ack = await a.push([del("space", work)]);
    expect(ack.results[0].status).toBe("applied");
    const msg = await b.changes();
    expect(msg.records.filter((r: any) => r.deleted).map((r: any) => r.id).sort()).toEqual([folder, t1, t2, work].sort());
    const seqs = msg.records.map((r: any) => r.seq);
    expect(new Set(seqs).size).toBe(seqs.length); // each repair has its own seq
    expect(b.get("tab", keep)!.deleted).toBe(false);

    // A tab created offline in the deleted Space goes with it.
    const late = await b.push([add("tab", uid("tab"), { place: place(work, "a9", "today") })]);
    expect(late.records[0].deleted).toBe(true);
  });

  it("deleting a folder moves its children to where the folder was, in their order", async () => {
    const { a, b, spaceId } = await twoDevices();
    const [outer, before, middle, after, sub, t1, t2, deep] = [uid("f"), uid("t"), uid("f"), uid("t"), uid("f"), uid("t"), uid("t"), uid("t")];
    await a.push([
      add("folder", outer, { place: place(spaceId, "a0") }),
      add("tab", before, { place: place(spaceId, "Zz", "pinned", outer) }),
      add("folder", middle, { place: place(spaceId, "a0", "pinned", outer) }),
      add("tab", after, { place: place(spaceId, "a5", "pinned", outer) }),
      add("tab", t1, { place: place(spaceId, "a0", "pinned", middle) }),
      add("tab", t2, { place: place(spaceId, "a1", "pinned", middle) }),
      add("folder", sub, { place: place(spaceId, "a2", "pinned", middle) }),
      add("tab", deep, { place: place(spaceId, "a0", "pinned", sub) }),
    ]);
    await b.changes();
    await a.push([del("folder", middle)]);
    await b.changes();

    for (const d of [a, b]) {
      const inOuter = [before, after, t1, t2, sub]
        .map((id) => d.get(id === sub ? "folder" : "tab", id)!)
        .map((r) => ({ id: r.id, place: r.body.place }));
      for (const r of inOuter) expect(r.place.parentId).toBe(outer);
      const order = inOuter.sort((x, y) => (x.place.position < y.place.position ? -1 : x.place.position > y.place.position ? 1 : 0)).map((r) => r.id);
      expect(order).toEqual([before, t1, t2, sub, after]);
      expect(d.get("tab", deep)!.body.place).toEqual(place(spaceId, "a0", "pinned", sub));
    }
    expect(a.snapshot()).toEqual(b.snapshot());
  });

  it("deleting a favourite clears it from the tabs it owned", async () => {
    const { a, b, spaceId } = await twoDevices();
    const [fav, t1, t2, other] = [uid("fav"), uid("tab"), uid("tab"), uid("tab")];
    await a.push([
      add("favourite", fav, { url: "https://fav.test/", name: "Fav", position: "a0" }),
      add("tab", t1, { place: place(spaceId, "a0", "today"), favouriteId: fav }),
      add("tab", t2, { place: place(spaceId, "a1", "today"), favouriteId: fav }),
      add("tab", other, { place: place(spaceId, "a2", "today"), favouriteId: null }),
    ]);
    await b.changes();
    const ack = await b.push([del("favourite", fav)]);
    expect(ack.records.map((r: any) => r.id).sort()).toEqual([fav, t1, t2].sort());
    const msg = await a.changes();
    for (const tab of [t1, t2]) {
      const record = msg.records.find((r: any) => r.id === tab);
      expect(record.body.favouriteId).toBeNull();
      expect(record.deleted).toBe(false);
    }
  });
});

describe("catching up", () => {
  it("brings a device back after a long gap, page by page", async () => {
    const { a, b, spaceId } = await twoDevices();
    b.close();
    const savedSeq = b.lastSeq;
    const ids: string[] = [];
    for (let batch = 0; batch < 3; batch++) {
      const changes = Array.from({ length: 400 }, (_, i) => {
        const id = uid("tab");
        ids.push(id);
        return add("tab", id, { place: place(spaceId, `a${batch}${String(i).padStart(3, "0")}`, "today") });
      });
      await a.push(changes);
    }
    await a.push([del("tab", ids[0]), add("tab", ids[1], { customTitle: "edited while away" })]);

    const back = await connect("B again", a.user);
    back.records.clear();
    for (const [k, v] of (b as any).records) back.records.set(k, v);
    back.send({ type: "hello", protocol: 1, lastSeq: savedSeq, epoch: b.epoch });
    const welcome = await back.next("welcome");
    expect(welcome.resync).toBeNull();
    let pages = 0;
    for (;;) {
      const page = await back.next("page");
      pages++;
      expect(page.records.length).toBeLessThanOrEqual(500);
      if (!page.more) break;
      back.send({ type: "pull", after: page.through });
    }
    expect(pages).toBe(3);
    expect(back.lastSeq).toBe(a.lastSeq);
    expect(back.get("tab", ids[0])!.deleted).toBe(true);
    expect(back.get("tab", ids[1])!.body.customTitle).toBe("edited while away");
    expect(back.snapshot()).toEqual(a.snapshot());
  });

  it("tells a device away longer than tombstone retention to start again", async () => {
    const { user, a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") })]);
    await b.changes();
    const oldSeq = b.lastSeq;
    const oldEpoch = b.epoch;
    b.close();

    await a.push([del("tab", tab)]);
    const pruned = await runInDurableObject(stub(user), (instance: UserSync) => instance.store.prune(Date.now() + 91 * DAY_MS));
    expect(pruned.removed).toBe(1);

    const back = await connect("B after 91 days", user);
    const welcome = await back.sync({ lastSeq: oldSeq, epoch: oldEpoch });
    expect(welcome.resync).toBe("too_far_behind");
    expect(back.get("tab", tab)).toBeUndefined(); // the tombstone is gone, so it must not rely on it
    expect(back.snapshot()).toEqual(a.snapshot());

    // A device that kept up is not affected.
    const fresh = await connect("A again", user);
    expect((await fresh.sync({ lastSeq: a.lastSeq, epoch: a.epoch })).resync).toBeNull();

    // Different storage, or a seq from the future, also means starting again.
    const other = await connect("other epoch", user);
    expect((await other.sync({ lastSeq: 3, epoch: "not-this-account" })).resync).toBe("epoch_changed");
    const ahead = await connect("ahead", user);
    expect((await ahead.sync({ lastSeq: 1_000_000, epoch: a.epoch })).resync).toBe("ahead_of_server");
  });

  it("keeps tombstones younger than 90 days", async () => {
    const { user, a, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") }), del("tab", tab)]);
    const pruned = await runInDurableObject(stub(user), (instance: UserSync) => instance.store.prune(Date.now() + 89 * DAY_MS));
    expect(pruned.removed).toBe(0);
  });
});

describe("retries", () => {
  it("applies a change id once, however often it is sent", async () => {
    const { a, b, spaceId } = await twoDevices();
    const tab = uid("tab");
    const change = add("tab", tab, { place: place(spaceId, "a0", "today"), page: { url: "https://once.test/", title: "Once" } });
    const first = await a.push([change]);
    await b.changes();
    const second = await a.push([change]);
    const third = await a.push([change]);
    expect(second.results[0]).toEqual({ ...first.results[0], duplicate: true });
    expect(third.results[0].seq).toBe(first.results[0].seq);
    expect(await b.quiet()).toBe(true);
    const welcome = await (await connect("C", a.user)).sync();
    expect(welcome.seq).toBe(first.results[0].seq);
  });

  it("applies a history batch once when it is sent twice", async () => {
    const { a } = await twoDevices();
    const batch = {
      changeId: uid("batch"),
      kind: "history",
      op: "merge",
      entries: [{ id: "example.com/once", url: "https://example.com/once", title: "Once", visits: 4, lastVisitedAt: 1000 }],
    };
    await a.push([batch]);
    const again = await a.push([batch]);
    expect(again.results[0].duplicate).toBe(true);
    expect(again.records).toEqual([]);
    expect(a.get("history", "example.com/once")!.body.visitCount).toBe(4);
  });
});

describe("history", () => {
  const entry = (id: string, visits: number, lastVisitedAt: number, title: string) => ({
    id,
    url: `https://${id}`,
    title,
    visits,
    lastVisitedAt,
  });
  const batch = (...entries: ReturnType<typeof entry>[]) => ({ changeId: uid("batch"), kind: "history", op: "merge", entries });

  it("adds visit counts and keeps the later date and title", async () => {
    const { a, b } = await twoDevices();
    await a.push([batch(entry("h.test/a", 2, 1000, "Old"))]);
    await b.push([batch(entry("h.test/a", 3, 2000, "New"))]);
    const ack = await a.push([batch(entry("h.test/a", 1, 500, "Older still"))]);
    expect(ack.records[0].body).toEqual({ url: "https://h.test/a", title: "New", visitCount: 6, lastVisitedAt: 2000 });
  });

  it("does not let an offline device bring cleared history back", async () => {
    const { user, a, b } = await twoDevices();
    await a.push([batch(entry("h.test/old", 5, 1000, "Old"), entry("h.test/gone", 1, 1500, "Gone"), entry("h.test/keep", 1, 9000, "Keep"))]);
    await b.changes();
    b.close();
    const offlineSeq = b.lastSeq;

    await a.push([add("marker", "clear-history", { before: 5000 })]);
    // An older clear arriving later does not move the marker back.
    const older = await a.push([add("marker", "clear-history", { before: 4000 })]);
    expect(older.results[0]).toMatchObject({ status: "ignored", reason: "unchanged" });

    const c = await connect("C", user);
    await c.sync();
    expect(c.get("history", "h.test/old")).toBeUndefined();
    expect(c.get("history", "h.test/keep")!.body.visitCount).toBe(1);

    // B comes back, catches up (learning the marker), and still uploads rows it had queued from before the clear.
    const back = await connect("B back", user);
    for (const [k, v] of (b as any).records) back.records.set(k, v);
    await back.sync({ lastSeq: offlineSeq, epoch: b.epoch });
    expect(back.get("history", "h.test/old")).toBeUndefined();
    const upload = await back.push([batch(entry("h.test/old", 2, 1200, "Old"), entry("h.test/gone", 1, 4999, "Gone"))]);
    expect(upload.results[0]).toMatchObject({ status: "ignored", reason: "cleared" });
    const newer = await back.push([batch(entry("h.test/old", 1, 6000, "Old again"))]);
    expect(newer.records[0].body).toMatchObject({ visitCount: 1, lastVisitedAt: 6000 });
  });

  it("removes one entry with a marker and keeps it removed", async () => {
    const { a, b } = await twoDevices();
    await a.push([batch(entry("h.test/one", 3, 1000, "One"), entry("h.test/two", 1, 1000, "Two"))]);
    await b.changes();
    await a.push([add("marker", "remove-history:h.test/one", { before: 1000 })]);
    await b.changes();
    expect(b.get("history", "h.test/one")).toBeUndefined();
    expect(b.get("history", "h.test/two")).toBeDefined();
    const stale = await b.push([batch(entry("h.test/one", 1, 900, "One"))]);
    expect(stale.results[0].reason).toBe("cleared");
  });
});

describe("seeding an empty account", () => {
  it("lets one of two devices seed at once and hands the other the account's state", async () => {
    const user = uniqueUser();
    const a = await connect("A", user);
    const b = await connect("B", user);
    await a.sync();
    await b.sync();
    expect(a.records.size + b.records.size).toBe(0);

    const seedOf = (name: string) => {
      const space = uid("space");
      return [add("space", space, { name }), add("tab", uid("tab"), { place: place(space, "a0", "today") }), add("setting", "searchEngine", { value: name })];
    };
    const seedA = seedOf("Home");
    const seedB = seedOf("home ");
    a.send({ type: "push", seed: true, changes: seedA });
    b.send({ type: "push", seed: true, changes: seedB });
    const ackA = await a.next("ack");
    const ackB = await b.next("ack");

    const [winner, loser, loserAck] = ackA.results[0].status === "applied" ? [a, b, ackB] : [b, a, ackA];
    expect(loserAck.results.every((r: any) => r.status === "rejected" && r.reason === "not_empty")).toBe(true);
    const reset = await loser.next("page");
    expect(reset.reset).toBe(true);
    expect(reset.more).toBe(false);
    expect(loser.snapshot()).toEqual(winner.snapshot());
    expect(Object.keys(loser.snapshot())).toHaveLength(3);

    // The loser merges (by Space name, on the device) and pushes ordinary changes; a seed is refused for good.
    const refused = await loser.push(seedOf("x"), { seed: true });
    expect(refused.results[0].reason).toBe("not_empty");
  });

  it("applies a seed all or nothing", async () => {
    const user = uniqueUser();
    const a = await connect("A", user);
    await a.sync();
    const space = uid("space");
    const ack = await a.push(
      [add("space", space, { name: "Home" }), add("tab", uid("tab"), { page: { url: "https://no-place.test/" } })],
      { seed: true },
    );
    expect(ack.results.map((r: any) => r.status)).toEqual(["rejected", "rejected"]);
    expect(ack.results[1].reason).toBe("invalid");
    const welcome = await (await connect("C", user)).sync();
    expect(welcome.seq).toBe(0);
  });
});

describe("sockets", () => {
  it("closes a socket at its maximum life with 4001", async () => {
    const { user, a } = await twoDevices();
    const alarm = await runInDurableObject(stub(user), (_: UserSync, state) => state.storage.getAlarm());
    expect(alarm).not.toBeNull();
    expect(alarm!).toBeLessThanOrEqual(Date.now() + MAX_SOCKET_MS);

    const closed = await runInDurableObject(stub(user), (instance: UserSync) => instance.closeExpired(Date.now() + MAX_SOCKET_MS + 1000));
    expect(closed).toBeGreaterThanOrEqual(2);
    expect((await a.waitClosed()).code).toBe(4001);
  });

  it("answers ping without JSON and reports protocol errors", async () => {
    const user = uniqueUser();
    const d = await connect("D", user);
    const pong = new Promise<string>((resolve) => {
      d.ws.addEventListener("message", (e) => {
        if (e.data === "pong") resolve(e.data);
      });
    });
    d.send("ping");
    expect(await pong).toBe("pong");

    d.send({ type: "push", changes: [] });
    expect((await d.next("error")).code).toBe("hello_required");
    d.send("{not json");
    expect((await d.next("error")).code).toBe("bad_message");
    await d.sync();
    d.send({ type: "pull", after: 0 });
    expect((await d.next("error")).code).toBe("already_live");
    d.send({ type: "push", changes: Array.from({ length: 501 }, () => add("space", uid("s"), {})) });
    expect((await d.next("error")).code).toBe("too_large");

    const old = await connect("old client", user);
    old.send({ type: "hello", protocol: 99, lastSeq: 0 });
    expect((await old.next("error")).code).toBe("unsupported_protocol");
    expect((await old.waitClosed()).code).toBe(4400);
  });

  it("rejects invalid changes one by one", async () => {
    const { a, spaceId } = await twoDevices();
    const ack = await a.push([
      add("tab", uid("tab"), { page: { url: "x" } }), // no place on create
      add("tab", uid("tab"), { place: { ...place(spaceId, "a0"), section: "sideways" } }),
      add("tab", uid("tab"), { place: place(spaceId, "not valid!") }),
      { changeId: uid("c"), kind: "planet", id: "x", op: "set", fields: {} },
      add("space", uid("space"), { blob: "x".repeat(70 * 1024) }),
      add("tab", uid("tab"), { place: place(spaceId, "a1") }),
    ]);
    expect(ack.results.map((r: any) => r.reason ?? r.status)).toEqual(["invalid", "invalid", "invalid", "invalid", "too_large", "applied"]);
  });
});
