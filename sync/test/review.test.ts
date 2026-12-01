/**
 * Tests for the fixes made after the first review: safe delivery, chunked messages, limits, clock clamping,
 * favourite links, refusing accidental creates, the alarm, and smaller repairs.
 */

import { env, exports } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import { authenticate } from "../src/auth";
import { forwardedRequest } from "../src/index";
import { CLOCK_ALLOWANCE_MS, DAY_MS, LIMITS, PUSH_RATE, QUOTAS } from "../src/protocol";
import { isValidKey, positionsBetween } from "../src/positions";
import { type UserSync, testLimits } from "../src/user-sync";
import { BASE, Device, add, clerk, del, deviceWithSpace, openSocket, place, set, token, uid, uniqueUser } from "./helpers";

const open: Device[] = [];
async function connect(name: string, user: string) {
  const device = await Device.connect(name, user);
  open.push(device);
  return device;
}
afterEach(() => {
  for (const d of open.splice(0)) d.close();
  clerk.handler = async () => new Response("{}", { status: 200 });
  clerk.calls.length = 0;
});

async function twoDevices() {
  const user = uniqueUser();
  const { device: a, spaceId } = await deviceWithSpace("A", user);
  open.push(a);
  const b = await connect("B", user);
  await b.sync();
  return { user, a, b, spaceId };
}

const stub = (user: string) => env.SYNC.getByName(user);
const inObject = <R>(user: string, fn: (instance: UserSync, state: DurableObjectState) => R | Promise<R>) =>
  runInDurableObject(stub(user), fn);

/** Collects every `changes` message that arrives within `ms`. */
async function drainChanges(device: Device, ms = 300) {
  const messages: any[] = [];
  const deadline = Date.now() + ms;
  for (;;) {
    const left = deadline - Date.now();
    if (left <= 0) return messages;
    try {
      messages.push(await device.next("changes", left));
    } catch {
      return messages;
    }
  }
}

describe("delivery is safe when a push fails part-way", () => {
  it("broadcasts what was committed, acks what was done, and closes the sender", async () => {
    const { user, a, b, spaceId } = await twoDevices();
    await inObject(user, (instance) => {
      const store = instance.store as any;
      const original = store.applyOne.bind(store);
      store.applyOne = (change: any, now: number, out: any) => {
        if (change.id === "boom") throw new Error("injected fault");
        return original(change, now, out);
      };
    });

    const first = uid("tab");
    a.send({ type: "push", changes: [add("tab", first, { place: place(spaceId, "a0", "today") }), add("tab", "boom", { place: place(spaceId, "a1", "today") }), add("tab", uid("tab"), { place: place(spaceId, "a2", "today") })] });
    const ack = await a.ack();
    expect(ack.results.map((r: any) => r.changeId)).toHaveLength(1);
    expect(ack.results[0].status).toBe("applied");
    expect((await a.next("error")).code).toBe("internal");
    expect((await a.waitClosed()).code).toBe(1011);

    // The other device got the committed change and is level with the server.
    const msg = await b.changes();
    expect(msg.records.map((r: any) => r.id)).toEqual([first]);
    const seq = await inObject(user, (instance) => instance.store.seq);
    expect(b.lastSeq).toBe(seq);

    await inObject(user, (instance) => {
      delete (instance.store as any).applyOne; // back to the class method
    });
  });

  it("still applies later changes after an ordinary rejection in the same push", async () => {
    const { a, spaceId } = await twoDevices();
    const ack = await a.push([
      add("tab", uid("tab"), { place: place(spaceId, "a0", "today") }),
      add("tab", uid("tab"), { place: { ...place(spaceId, "a1"), section: "nowhere" } }),
      add("tab", uid("tab"), { place: place(spaceId, "a2", "today") }),
    ]);
    expect(ack.results.map((r: any) => r.status)).toEqual(["applied", "rejected", "applied"]);
  });
});

describe("large acks and broadcasts are split", () => {
  it("splits a large Space delete into ordered parts within the page limits", async () => {
    const { user, a, b, spaceId: home } = await twoDevices();
    const work = uid("space");
    await a.push([add("space", work, { name: "Work" })]);
    for (let batch = 0; batch < 3; batch++) {
      await a.push(
        Array.from({ length: 400 }, (_, i) =>
          add("tab", uid("tab"), { place: place(work, `a${batch}${String(i).padStart(3, "1")}`, "today"), page: { url: `https://x.test/${i}`, title: "x".repeat(200) } }),
        ),
      );
    }
    await drainChanges(b);

    a.send({ type: "push", changes: [del("space", work)] });
    const ack = await a.ack();
    expect(ack.parts).toBeGreaterThanOrEqual(3);
    expect(ack.records).toHaveLength(1201);
    expect(ack.results).toEqual([expect.objectContaining({ status: "applied" })]);

    const messages = await drainChanges(b, 500);
    expect(messages.length).toBeGreaterThanOrEqual(3);
    const seqs = messages.flatMap((m) => m.records.map((r: any) => r.seq));
    expect(seqs).toEqual([...seqs].sort((x, y) => x - y));
    expect(seqs).toHaveLength(1201);
    for (const m of messages) {
      expect(m.records.length).toBeLessThanOrEqual(LIMITS.pageRecords);
      expect(JSON.stringify(m).length).toBeLessThan(LIMITS.pageBytes + 70 * 1024);
    }
    expect(b.lastSeq).toBe(a.lastSeq);
    expect(b.get("space", home)!.deleted).toBe(false);

    // A new device mid catch-up (more than one page) may not push yet.
    const c = await connect("C", user);
    c.send({ type: "hello", protocol: 1, lastSeq: 0 });
    await c.next("welcome");
    const page = await c.next("page");
    expect(page.more).toBe(true);
    c.send({ type: "push", changes: [add("space", uid("space"), { name: "Too early" })] });
    expect((await c.next("error")).code).toBe("not_live");
  });
});

describe("limits", () => {
  it("rejects creates over a per-kind cap with quota", async () => {
    const { user, a, spaceId } = await twoDevices();
    await inObject(user, (instance) => {
      instance.store.quotas.records.tab = 2;
    });
    const ack = await a.push([
      add("tab", uid("tab"), { place: place(spaceId, "a0", "today") }),
      add("tab", uid("tab"), { place: place(spaceId, "a1", "today") }),
      add("tab", uid("tab"), { place: place(spaceId, "a2", "today") }),
    ]);
    expect(ack.results.map((r: any) => r.reason ?? r.status)).toEqual(["applied", "applied", "quota"]);
    expect(ack.results[2].message).toBe("This account has reached its storage limit.");
  });

  it("caps history rows, markers and total size", async () => {
    const { user, a } = await twoDevices();
    await inObject(user, (instance) => {
      instance.store.quotas.historyRows = 2;
      instance.store.quotas.markers = 1;
    });
    const entry = (id: string) => ({ id, url: `https://${id}`, title: id, visits: 1, lastVisitedAt: 1000 });
    const batch = (...ids: string[]) => ({ changeId: uid("batch"), kind: "history", op: "merge", entries: ids.map(entry) });
    expect((await a.push([batch("h/1", "h/2")])).results[0].status).toBe("applied");
    expect((await a.push([batch("h/1", "h/3")])).results[0].reason).toBe("quota");
    expect(a.get("history", "h/1")!.body.visitCount).toBe(1); // the refused batch changed nothing

    expect((await a.push([add("marker", "remove-history:h/1", { before: 1000 })])).results[0].status).toBe("applied");
    expect((await a.push([add("marker", "remove-history:h/2", { before: 1000 })])).results[0].reason).toBe("quota");

    await inObject(user, (instance) => {
      instance.store.quotas.databaseBytes = 1;
    });
    expect((await a.push([add("space", uid("space"), { name: "No room" })])).results[0].reason).toBe("quota");
  });

  it("closes the oldest socket when the per-user cap is reached, and accepts the new one", async () => {
    const user = uniqueUser();
    const first = await connect("first", user);
    await inObject(user, (instance) => {
      instance.store.quotas.sockets = 2;
    });
    const second = await connect("second", user);
    const third = await connect("third", user);
    expect((await first.waitClosed()).code).toBe(4004);
    expect(second.closed).toBeNull();
    await third.sync(); // the new socket works
    await second.sync();
    expect(third.closed).toBeNull();
  });

  it("rate-limits by the number of changes, not the number of pushes", async () => {
    const user = uniqueUser();
    await connect("warm-up", user); // creates the object so the rate can be set before the next socket opens
    await inObject(user, (instance) => {
      instance.pushRate = { capacity: 5, refillPerSecond: 0.01 };
    });
    const d = await connect("busy", user);
    await d.sync();
    const ack = await d.push([1, 2, 3].map((n) => add("space", uid("space"), { name: `${n}` })));
    expect(ack.results.every((r: any) => r.status === "applied")).toBe(true);
    // Two tokens left: a push of three changes is refused, though it is only the second push.
    d.send({ type: "push", changes: [4, 5, 6].map((n) => add("space", uid("space"), { name: `${n}` })) });
    const error = await d.next("error");
    expect(error.code).toBe("rate_limited");
    expect(error.retryAfterMs).toBeGreaterThan(50_000); // one token short at 0.01 a second
    // A history batch costs one token per entry.
    const entries = [1, 2, 3].map((n) => ({ id: `h/${n}`, url: `https://h/${n}`, title: "h", visits: 1, lastVisitedAt: 1000 }));
    d.send({ type: "push", changes: [{ changeId: uid("batch"), kind: "history", op: "merge", entries }] });
    expect((await d.next("error")).code).toBe("rate_limited");
    const small = await d.push([add("space", uid("space"), { name: "fits" })]);
    expect(small.results[0].status).toBe("applied");
  });

  it("does not charge the seed that fills an empty account, and caps any push's cost at the bucket", async () => {
    const user = uniqueUser();
    await connect("warm-up", user);
    await inObject(user, (instance) => {
      instance.pushRate = { capacity: 5, refillPerSecond: 0.01 };
    });
    const d = await connect("seeder", user);
    await d.sync();
    const seed = Array.from({ length: 20 }, (_, i) => add("space", uid("space"), { name: `S${i}` }));
    const seeded = await d.push(seed, { seed: true });
    expect(seeded.results.every((r: any) => r.status === "applied")).toBe(true);
    // The bucket is still full: a second seed (20 changes, charged as 5, the whole bucket) is let through and refused.
    const again = await d.push(Array.from({ length: 20 }, () => add("space", uid("space"), { name: "x" })), { seed: true });
    expect(again.results[0].reason).toBe("not_empty");
    await d.next("page"); // the reset catch-up after a refused seed
    d.send({ type: "push", changes: [add("space", uid("space"), { name: "y" })] });
    expect((await d.next("error")).code).toBe("rate_limited");
  });

  it("keeps the remembered change ids at their cap, oldest dropped first", async () => {
    const { user, a } = await twoDevices();
    await inObject(user, (instance) => {
      instance.store.quotas.appliedChanges = 3;
    });
    const changes = Array.from({ length: 5 }, (_, i) => add("space", uid("space"), { name: `S${i}` }));
    await a.push(changes);
    const kept = await inObject(user, (_, state) =>
      state.storage.sql.exec<{ change_id: string }>(`SELECT change_id FROM applied_changes`).toArray().map((r) => r.change_id),
    );
    expect(kept).toHaveLength(3);
    expect(kept).toContain(changes[4].changeId);
    expect(kept).not.toContain(changes[0].changeId);
    expect((await a.push([changes[4]])).results[0].duplicate).toBe(true);
  });
});

describe("clocks that run ahead", () => {
  it("clamps lastActive, lastVisitedAt and clear-history to server time plus a few minutes", async () => {
    const { a, spaceId } = await twoDevices();
    const farFuture = Date.now() + 365 * DAY_MS;
    const tab = uid("tab");
    const ack = await a.push([
      add("tab", tab, { place: place(spaceId, "a0", "today"), lastActive: farFuture }),
      { changeId: uid("batch"), kind: "history", op: "merge", entries: [{ id: "f/1", url: "https://f/1", title: "F", visits: 1, lastVisitedAt: farFuture }] },
      add("marker", "clear-history", { before: farFuture }),
    ]);
    const limit = Date.now() + CLOCK_ALLOWANCE_MS + 1000;
    const lastActive = ack.records.find((r: any) => r.id === tab).body.lastActive;
    expect(lastActive).toBeLessThanOrEqual(limit);
    const marker = ack.records.find((r: any) => r.id === "clear-history").body.before;
    expect(marker).toBeLessThanOrEqual(limit);
    expect(marker).toBeGreaterThan(Date.now());
    const visit = ack.records.find((r: any) => r.kind === "history");
    expect(visit === undefined || visit.body.lastVisitedAt <= limit).toBe(true);
  });
});

describe("references are repaired on accept", () => {
  it("drops a tab's link to a favourite that is unknown or deleted", async () => {
    const { a, spaceId } = await twoDevices();
    const [live, gone] = [uid("fav"), uid("fav")];
    await a.push([add("favourite", live, { url: "https://l/" }), add("favourite", gone, { url: "https://g/" })]);
    await a.push([del("favourite", gone)]);
    const [t1, t2, t3] = [uid("tab"), uid("tab"), uid("tab")];
    const ack = await a.push([
      add("tab", t1, { place: place(spaceId, "a0", "today"), favouriteId: live }),
      add("tab", t2, { place: place(spaceId, "a1", "today"), favouriteId: gone }),
      add("tab", t3, { place: place(spaceId, "a2", "today"), favouriteId: "never-sent" }),
    ]);
    const body = (id: string) => ack.records.find((r: any) => r.id === id).body;
    expect(body(t1).favouriteId).toBe(live);
    expect(body(t2).favouriteId).toBeNull();
    expect(body(t3).favouriteId).toBeNull();
  });

  it("fixes up children that arrived before their folder", async () => {
    const { a, b, spaceId: s1 } = await twoDevices();
    const s2 = uid("space");
    const [folder, tab] = [uid("folder"), uid("tab")];
    await a.push([add("space", s2, { name: "Two" })]);
    await a.push([add("tab", tab, { place: place(s1, "a0", "pinned", folder) })]); // folder not sent yet
    const ack = await a.push([add("folder", folder, { place: place(s2, "a0", "pinned") })]);
    expect(ack.records.find((r: any) => r.id === tab).body.place).toEqual(place(s2, "a0", "pinned", folder));
    await drainChanges(b);
    expect(b.get("tab", tab)!.body.place.spaceId).toBe(s2);
  });

  it("keeps folders in Pinned only: other sections drop a tab's parent, and folders elsewhere are refused", async () => {
    const { a, spaceId } = await twoDevices();
    const [folder, t1, t2] = [uid("folder"), uid("tab"), uid("tab")];
    await a.push([
      add("folder", folder, { place: place(spaceId, "a0") }),
      add("tab", t1, { place: place(spaceId, "a0", "pinned", folder) }),
      add("tab", t2, { place: place(spaceId, "a1", "pinned", folder) }),
    ]);
    const today = await a.push([set("tab", t1, { place: place(spaceId, "b0", "today", folder) })]);
    expect(today.records[0].body.place).toEqual(place(spaceId, "b0", "today", null));
    const archive = await a.push([set("tab", t2, { place: place(spaceId, "b1", "archive", folder) })]);
    expect(archive.records[0].body.place).toEqual(place("archive", "b1", "archive", null));

    for (const section of ["today", "archive"]) {
      const moved = await a.push([set("folder", folder, { place: place(spaceId, "a0", section) })]);
      expect(moved.results[0]).toMatchObject({ status: "rejected", reason: "invalid" });
      const created = await a.push([add("folder", uid("folder"), { place: place(spaceId, "a0", section) })]);
      expect(created.results[0]).toMatchObject({ status: "rejected", reason: "invalid" });
    }
  });
});

describe("kept counts", () => {
  const actual = (state: DurableObjectState) => {
    const sql = state.storage.sql;
    const byKind = Object.fromEntries(
      sql.exec<{ kind: string; n: number }>(`SELECT kind, COUNT(*) AS n FROM records GROUP BY kind`).toArray().map((r) => [r.kind, r.n]),
    );
    return {
      ...byKind,
      history: sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM history`).one().n,
      markers: sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM markers`).one().n,
    };
  };
  const kept = (instance: UserSync) => {
    const counts: Record<string, number> = {};
    for (const key of ["space", "tab", "folder", "favourite", "saved", "setting", "history", "markers"]) {
      const n = instance.store.count(key);
      if (n > 0 || key === "history" || key === "markers") counts[key] = n;
    }
    return counts;
  };
  const check = (user: string) =>
    inObject(user, (instance, state) => {
      expect(kept(instance)).toEqual(actual(state));
    });

  it("stay right through create, delete, prune, revive, history and markers", async () => {
    const { user, a, spaceId } = await twoDevices();
    await check(user);
    const tabs = [uid("tab"), uid("tab"), uid("tab")];
    await a.push(tabs.map((id, i) => add("tab", id, { place: place(spaceId, `a${i}`, "today") })));
    await a.push([del("tab", tabs[0]), del("tab", uid("never-seen")), add("favourite", uid("fav"), { url: "https://f/" })]);
    await check(user);
    await a.push([add("tab", tabs[0], { place: place(spaceId, "a9", "today") }, { create: true })]); // revive
    await check(user);
    await a.push([del("tab", tabs[1])]);
    await inObject(user, (instance) => instance.store.prune(Date.now() + 91 * DAY_MS));
    await check(user);
    await a.push([add("tab", tabs[1], { place: place(spaceId, "a8", "today") })]); // created again after pruning
    const entries = ["h/1", "h/2", "h/3"].map((id) => ({ id, url: `https://${id}`, title: id, visits: 1, lastVisitedAt: 1000 }));
    await a.push([{ changeId: uid("batch"), kind: "history", op: "merge", entries }]);
    await a.push([add("marker", "remove-history:h/1", { before: 1000 })]);
    await check(user);
    await a.push([add("marker", "clear-history", { before: 2000 })]);
    await check(user);
    await inObject(user, (instance) => instance.store.prune(Date.now() + 200 * DAY_MS));
    await check(user);
  });

  it("are built from the table when missing, so an existing store keeps working", async () => {
    const { user, a, spaceId } = await twoDevices();
    await a.push([add("tab", uid("tab"), { place: place(spaceId, "a0", "today") })]);
    await inObject(user, (_, state) => {
      state.storage.sql.exec(`DELETE FROM meta WHERE key LIKE 'count:%'`);
    });
    await check(user);
    await a.push([add("tab", uid("tab"), { place: place(spaceId, "a1", "today") })]);
    await check(user);
  });

  it("stay right through a seed and an account wipe", async () => {
    const user = uniqueUser();
    const d = await connect("seeder", user);
    await d.sync();
    const space = uid("space");
    await d.push([add("space", space, { name: "Home" }), add("tab", uid("tab"), { place: place(space, "a0", "today") })], { seed: true });
    await check(user);
    // A refused seed (all or nothing) leaves the counts alone.
    const other = uniqueUser();
    const e = await connect("bad seed", other);
    await e.sync();
    await e.push([add("space", uid("space"), { name: "x" }), add("tab", uid("tab"), { page: {} })], { seed: true });
    await check(other);
    expect(await inObject(other, (instance) => instance.store.count("space"))).toBe(0);

    await inObject(user, (instance) => instance.store.markDeletedAndWipe(Date.now(), user));
    const meta = await inObject(user, (_, state) =>
      state.storage.sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM sqlite_master WHERE name = 'meta'`).one().n,
    );
    expect(meta).toBe(0); // the counts went with everything else
  });
});

describe("no accidental resurrection", () => {
  it("refuses a plain edit to a record the server has never seen or has pruned", async () => {
    const { user, a, spaceId } = await twoDevices();
    const never = await a.push([set("tab", uid("tab"), { place: place(spaceId, "a0", "today") })]);
    expect(never.results[0]).toMatchObject({ status: "rejected", reason: "unknown_record" });

    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") }), del("tab", tab)]);
    await inObject(user, (instance) => instance.store.prune(Date.now() + 91 * DAY_MS));
    const stale = await a.push([set("tab", tab, { customTitle: "from a device away for months" })]);
    expect(stale.results[0].reason).toBe("unknown_record");
    const deliberate = await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") })]);
    expect(deliberate.results[0].status).toBe("applied");
  });
});

describe("the alarm", () => {
  it("prunes old tombstones and closes sockets past their life", async () => {
    const { user, a, spaceId } = await twoDevices();
    const tab = uid("tab");
    await a.push([add("tab", tab, { place: place(spaceId, "a0", "today") }), del("tab", tab)]);
    await inObject(user, (instance, state) => {
      state.storage.sql.exec(`UPDATE records SET deleted_at = ? WHERE id = ?`, Date.now() - 91 * DAY_MS, tab);
      instance.store.nextPrune = Date.now() - 1;
      for (const connection of instance.getConnections<any>()) connection.setState({ ...connection.state, expiresAt: Date.now() - 1 });
    });
    expect(await runDurableObjectAlarm(stub(user))).toBe(true);
    expect((await a.waitClosed()).code).toBe(4001);
    const after = await inObject(user, (instance) => ({ tab: instance.store.getRecord("tab", tab), horizon: instance.store.horizon }));
    expect(after.tab).toBeNull();
    expect(after.horizon).toBeGreaterThan(0);
  });

  it("retries deleting the Clerk user until it succeeds, still refusing the user meanwhile", async () => {
    const user = uniqueUser("stranded");
    await deviceWithSpace("A", user);
    clerk.handler = async () => new Response("down", { status: 503 });
    const res = await exports.default.fetch(`${BASE}/v1/account`, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${await token({ sub: user })}` },
    });
    expect(res.status).toBe(502);
    expect(await res.json()).toMatchObject({ dataDeleted: true, retrying: true });

    const pending = await inObject(user, async (instance, state) => ({ row: instance.store.deletion(), alarm: await state.storage.getAlarm() }));
    expect(pending.row!.clerk_deleted_at).toBeNull();
    expect(pending.row!.clerk_attempts).toBe(1);
    expect(pending.alarm).not.toBeNull();

    // Still down at the first retry: it backs off further.
    expect(await runDurableObjectAlarm(stub(user))).toBe(true);
    const second = await inObject(user, (instance) => instance.store.deletion()!);
    expect(second.clerk_attempts).toBe(2);
    expect(second.clerk_next_attempt_at! - Date.now()).toBeGreaterThan(60_000);

    clerk.handler = async () => new Response("{}", { status: 200 });
    expect(await runDurableObjectAlarm(stub(user))).toBe(true);
    const done = await inObject(user, (instance) => instance.store.deletion()!);
    expect(done.clerk_deleted_at).not.toBeNull();
    expect(clerk.calls.map((r) => r.url)).toEqual(Array(3).fill(`${env.CLERK_API_URL}/v1/users/${user}`));
    expect(await runDurableObjectAlarm(stub(user))).toBe(false); // nothing left to do

    const again = await openSocket({ Authorization: `Bearer ${await token({ sub: user })}` });
    expect(again.status).toBe(410);
  });

  it("does not accept an expired token for account deletion, even within the socket tolerance", async () => {
    const user = uniqueUser();
    const expired = await token({ sub: user, expiresIn: -60 });
    const sock = await openSocket({ Authorization: `Bearer ${expired}` });
    expect(sock.status).toBe(101);
    sock.webSocket!.accept();
    sock.webSocket!.close(1000, "done");
    const res = await exports.default.fetch(`${BASE}/v1/account`, { method: "DELETE", headers: { Authorization: `Bearer ${expired}` } });
    expect(res.status).toBe(401);
    expect(clerk.calls).toHaveLength(0);
  });
});

describe("the Worker", () => {
  it("answers 503, not 401, when Clerk's keys cannot be fetched", async () => {
    const request = new Request(`${BASE}/v1/sync`, { headers: { Authorization: `Bearer ${await token({ sub: uniqueUser() })}` } });
    const result = await authenticate(request, { ...env, CLERK_JWKS_URL: "https://jwks-down.test/.well-known/jwks.json" });
    expect(result).toMatchObject({ ok: false, status: 503 });
  });

  it("does not pass client headers such as x-partykit-props to the Durable Object", async () => {
    const incoming = new Request(`${BASE}/v1/sync?_pk=chosen&room=other`, {
      headers: {
        Upgrade: "websocket",
        "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
        Authorization: "Bearer secret",
        "x-partykit-props": btoa(JSON.stringify({ evil: true })),
        "x-partykit-room": "someone-else",
        Cookie: "a=b",
      },
    });
    const forwarded = forwardedRequest(incoming);
    expect(forwarded.url).toBe("https://user-sync.internal/v1/sync");
    expect([...forwarded.headers.keys()].sort()).toEqual(["sec-websocket-key", "upgrade"]);

    // And a real upgrade carrying them still lands in the token's own object.
    const user = uniqueUser();
    const res = await openSocket({ Authorization: `Bearer ${await token({ sub: user })}`, "x-partykit-room": "someone-else" });
    expect(res.status).toBe(101);
    res.webSocket!.accept();
    res.webSocket!.close(1000, "done");
  });
});

describe("positions made by the server", () => {
  it("makes valid keys in order between valid keys", () => {
    for (const [lo, hi, n] of [["a0", "a1", 5], ["a0", null, 40], ["Zz", "a0", 3], ["a0V", "a0W", 7]] as const) {
      const keys = positionsBetween(lo, hi, n)!;
      expect(keys).toHaveLength(n);
      for (const k of keys) {
        expect(isValidKey(k)).toBe(true);
        expect(k > lo).toBe(true);
        if (hi) expect(k < hi).toBe(true);
      }
      expect([...keys].sort()).toEqual(keys);
    }
  });

  it("falls back to plain strings between positions that are not valid keys", () => {
    const keys = positionsBetween("a0000", "a0001", 3)!;
    expect(keys).toHaveLength(3);
    for (const k of keys) expect(k > "a0000" && k < "a0001").toBe(true);
    expect(positionsBetween("a0", "a0", 1)).toBeNull();
  });
});

describe("the account-wide Archive", () => {
  const archived = (position: string) => ({ spaceId: "archive", section: "archive", parentId: null, position });

  it("refuses a space record with the reserved id archive, on create, edit and delete", async () => {
    const { a } = await twoDevices();
    const ack = await a.push([
      add("space", "archive", { name: "Sneaky" }),
      set("space", "archive", { name: "Sneaky" }),
      del("space", "archive"),
    ]);
    expect(ack.results.map((r: any) => r.reason)).toEqual(["invalid", "invalid", "invalid"]);
    const welcome = await (await connect("C", a.user)).sync();
    expect(welcome.seq).toBe(a.lastSeq); // nothing was written
  });

  it("keeps archived tabs when every other Space but one is deleted", async () => {
    const { a, b, spaceId: home } = await twoDevices();
    const [work, play] = [uid("space"), uid("space")];
    const [t1, t2] = [uid("tab"), uid("tab")];
    await a.push([add("space", work, { name: "Work" }), add("space", play, { name: "Play" })]);
    await a.push([add("tab", t1, { place: archived("a0") }), add("tab", t2, { place: archived("a1") })]);
    await a.push([del("space", work), del("space", play)]);
    const last = await a.push([del("space", home)]);
    expect(last.results[0].reason).toBe("last_space");
    await drainChanges(b);
    for (const d of [a, b]) {
      expect(d.get("tab", t1)!.deleted).toBe(false);
      expect(d.get("tab", t2)!.body.place).toEqual(archived("a1"));
    }
  });

  it("refuses archive as the Space of a pinned or Today tab", async () => {
    const { a } = await twoDevices();
    const ack = await a.push([
      add("tab", uid("tab"), { place: { spaceId: "archive", section: "pinned", parentId: null, position: "a0" } }),
      add("tab", uid("tab"), { place: { spaceId: "archive", section: "today", parentId: null, position: "a0" } }),
      add("folder", uid("folder"), { place: { spaceId: "archive", section: "pinned", parentId: null, position: "a0" } }),
    ]);
    expect(ack.results.map((r: any) => r.reason)).toEqual(["invalid", "invalid", "invalid"]);
  });

  it("rewrites an archived tab that names a real Space to the shared Archive", async () => {
    const { a, spaceId } = await twoDevices();
    const tab = uid("tab");
    const ack = await a.push([add("tab", tab, { place: { spaceId, section: "archive", parentId: null, position: "a0" } })]);
    expect(ack.records[0].body.place).toEqual(archived("a0"));
    // Moving it out of the Archive again names a real Space.
    const back = await a.push([set("tab", tab, { place: place(spaceId, "a0", "today") })]);
    expect(back.records[0].body.place).toEqual(place(spaceId, "a0", "today"));
  });
});

describe("lower limits for a local test run", () => {
  const base = { ...env, CLERK_ISSUER: "https://dev-instance.clerk.accounts.dev" };

  it("lowers limits from TEST_LIMITS, never raises them, and ignores it under the production issuer", () => {
    const lowered = testLimits({ ...base, TEST_LIMITS: JSON.stringify({ pushRate: { capacity: 5 }, quotas: { sockets: 3, records: { tab: 10 }, databaseBytes: 1e15 } }) });
    expect(lowered!.pushRate).toEqual({ capacity: 5, refillPerSecond: PUSH_RATE.refillPerSecond });
    expect(lowered!.quotas.sockets).toBe(3);
    expect(lowered!.quotas.records.tab).toBe(10);
    expect(lowered!.quotas.records.space).toBe(QUOTAS.records.space);
    expect(lowered!.quotas.databaseBytes).toBe(QUOTAS.databaseBytes); // higher than the default: ignored

    expect(testLimits({ ...base, CLERK_ISSUER: "https://clerk.browsa.app", TEST_LIMITS: '{"quotas":{"sockets":1}}' })).toBeNull();
    expect(testLimits({ ...base })).toBeNull();
    expect(testLimits({ ...base, TEST_LIMITS: "not json" })).toBeNull();
    expect(testLimits({ ...base, TEST_LIMITS: '{"quotas":{"sockets":-1,"markers":"x"}}' })!.quotas.sockets).toBe(QUOTAS.sockets);
  });
});
