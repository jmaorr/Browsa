import { env, exports } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";
import type { UserSync } from "../src/user-sync";
import { add, BASE, clerk, Device, deviceWithSpace, openSocket, place, token, uid, uniqueUser } from "./helpers";

async function deleteAccount(user: string) {
  return exports.default.fetch(`${BASE}/v1/account`, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${await token({ sub: user })}` },
  });
}

afterEach(() => {
  clerk.handler = async () => new Response("{}", { status: 200 });
  clerk.calls.length = 0;
});

describe("account deletion", () => {
  it("wipes the data, closes open sockets, deletes the Clerk user, and refuses the user from then on", async () => {
    const user = uniqueUser("leaving");
    const { device: a, spaceId } = await deviceWithSpace("A", user);
    const b = await Device.connect("B", user);
    await b.sync();
    await a.push([add("tab", uid("tab"), { place: place(spaceId, "a0", "today") })]);
    await b.changes();

    const res = await deleteAccount(user);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ deleted: true });

    // Clerk was asked to delete exactly this user, with the secret key.
    expect(clerk.calls).toHaveLength(1);
    expect(clerk.calls[0].method).toBe("DELETE");
    expect(clerk.calls[0].url).toBe(`${env.CLERK_API_URL}/v1/users/${user}`);
    expect(clerk.calls[0].headers.get("Authorization")).toBe(`Bearer ${env.CLERK_SECRET_KEY}`);

    // Both open sockets are closed with the account-deleted code.
    expect((await a.waitClosed()).code).toBe(4003);
    expect((await b.waitClosed()).code).toBe(4003);

    // New connections are refused at the handshake.
    const again = await openSocket({ Authorization: `Bearer ${await token({ sub: user })}` });
    expect(again.status).toBe(410);
    expect(again.webSocket).toBeNull();

    // Nothing is left but the mark.
    const left = await runInDurableObject(env.SYNC.getByName(user), (instance: UserSync, state) => ({
      deleted: instance.store.isDeleted(),
      tables: state.storage.sql
        .exec<{ name: string }>(`SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '\\_%' ESCAPE '\\' AND name NOT LIKE 'sqlite%'`)
        .toArray()
        .map((r) => r.name),
    }));
    expect(left.deleted).toBe(true);
    expect(left.tables).toEqual(["account_deleted"]);
  });

  it("refuses writes from a socket that was open when the account was deleted", async () => {
    const user = uniqueUser("racing");
    const { device: a, spaceId } = await deviceWithSpace("A", user);

    // Delete from inside the object, then have the still-open socket push before it hears of the close.
    await runInDurableObject(env.SYNC.getByName(user), (instance: UserSync) => instance.store.markDeletedAndWipe(Date.now(), user));
    a.send({ type: "push", changes: [add("tab", uid("tab"), { place: place(spaceId, "a0", "today") })] });
    const error = await a.next("error");
    expect(error.code).toBe("account_deleted");
    expect((await a.waitClosed()).code).toBe(4003);

    const state = await runInDurableObject(env.SYNC.getByName(user), (instance: UserSync) => instance.store.isDeleted());
    expect(state).toBe(true);
  });

  it("reports failure if Clerk refuses, and succeeds when retried", async () => {
    const user = uniqueUser("retry");
    const { device } = await deviceWithSpace("A", user);
    clerk.handler = async () => new Response("boom", { status: 500 });

    const failed = await deleteAccount(user);
    expect(failed.status).toBe(502);
    expect(await failed.json()).toEqual({ deleted: false, step: "clerk", dataDeleted: true, retrying: true });
    expect((await device.waitClosed()).code).toBe(4003);

    clerk.handler = async () => new Response("{}", { status: 200 });
    const retried = await deleteAccount(user);
    expect(retried.status).toBe(200);
    expect(clerk.calls).toHaveLength(2);
  });

  it("treats a Clerk user that is already gone as deleted", async () => {
    const user = uniqueUser("gone");
    clerk.handler = async () => new Response('{"errors":[{"code":"resource_not_found"}]}', { status: 404 });
    const res = await deleteAccount(user);
    expect(res.status).toBe(200);
  });

  it("only deletes the caller's own account", async () => {
    const leaving = uniqueUser("leaving");
    const staying = uniqueUser("staying");
    const { device: stays } = await deviceWithSpace("stays", staying);
    expect((await deleteAccount(leaving)).status).toBe(200);
    expect(clerk.calls[0].url.endsWith(`/v1/users/${leaving}`)).toBe(true);
    stays.send({ type: "push", changes: [add("space", uid("space"), { name: "Still here" })] });
    expect((await stays.next("ack")).results[0].status).toBe("applied");
    stays.close();
  });
});
