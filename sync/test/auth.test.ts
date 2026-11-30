import { exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { BASE, Device, openSocket, set, strangerKey, token, uid, uniqueUser } from "./helpers";

async function upgradeWith(headers: Record<string, string>, path?: string) {
  const res = await openSocket(headers, path);
  if (res.webSocket) {
    res.webSocket.accept();
    res.webSocket.close(1000, "test");
  }
  return res;
}

const bearer = async (options: Parameters<typeof token>[0]) => ({ Authorization: `Bearer ${await token(options)}` });

describe("the Worker checks the token before anything reaches the Durable Object", () => {
  it("answers health without auth", async () => {
    const res = await exports.default.fetch(`${BASE}/v1/health`);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
  });

  it("accepts a good token", async () => {
    const res = await upgradeWith(await bearer({ sub: uniqueUser() }));
    expect(res.status).toBe(101);
  });

  it("refuses a missing token with 401 and no socket", async () => {
    const res = await openSocket({});
    expect(res.status).toBe(401);
    expect(res.webSocket).toBeNull();
  });

  it("ignores a token in the URL", async () => {
    const t = await token({ sub: uniqueUser() });
    const res = await openSocket({}, `/v1/sync?token=${t}`);
    expect(res.status).toBe(401);
  });

  it("refuses a bad signature", async () => {
    const res = await openSocket(await bearer({ sub: uniqueUser(), key: await strangerKey() }));
    expect(res.status).toBe(401);
    expect(res.webSocket).toBeNull();
  });

  it("refuses a token that expired more than 5 minutes ago", async () => {
    const res = await openSocket(await bearer({ sub: uniqueUser(), expiresIn: -6 * 60 }));
    expect(res.status).toBe(401);
  });

  it("allows a token that expired within the clock tolerance", async () => {
    const res = await upgradeWith(await bearer({ sub: uniqueUser(), expiresIn: -2 * 60 }));
    expect(res.status).toBe(101);
  });

  it("refuses a token from another issuer", async () => {
    const res = await openSocket(await bearer({ sub: uniqueUser(), iss: "https://clerk.someone-else.test" }));
    expect(res.status).toBe(401);
  });

  it("refuses a token for the wrong authorised party with 403", async () => {
    const res = await openSocket(await bearer({ sub: uniqueUser(), azp: "https://evil.test" }));
    expect(res.status).toBe(403);
    expect(res.webSocket).toBeNull();
  });

  it("accepts a token with no authorised party (native SDKs)", async () => {
    const res = await upgradeWith(await bearer({ sub: uniqueUser(), azp: null }));
    expect(res.status).toBe(101);
  });

  it("refuses a token without a subject", async () => {
    const res = await openSocket(await bearer({}));
    expect(res.status).toBe(401);
  });

  it("refuses garbage in the Authorization header", async () => {
    const res = await openSocket({ Authorization: "Bearer not.a.jwt" });
    expect(res.status).toBe(401);
  });

  it("asks for a WebSocket upgrade on /v1/sync", async () => {
    const res = await exports.default.fetch(`${BASE}/v1/sync`, { headers: await bearer({ sub: uniqueUser() }) });
    expect(res.status).toBe(426);
  });

  it("refuses account deletion without a valid token", async () => {
    const res = await exports.default.fetch(`${BASE}/v1/account`, { method: "DELETE" });
    expect(res.status).toBe(401);
    const bad = await exports.default.fetch(`${BASE}/v1/account`, {
      method: "DELETE",
      headers: await bearer({ sub: uniqueUser(), key: await strangerKey() }),
    });
    expect(bad.status).toBe(401);
  });
});

describe("a token for user A never reaches user B's data", () => {
  it("routes only by the token's subject, whatever the URL says", async () => {
    const alice = uniqueUser("alice");
    const bob = uniqueUser("bob");

    const bobDevice = await Device.connect("bob", bob);
    await bobDevice.sync();
    const bobSpace = uid("space");
    await bobDevice.push([set("space", bobSpace, { name: "Bob's" })]);

    // Alice tries to name Bob's object in every way a URL could.
    for (const path of [`/v1/sync?user=${bob}`, `/v1/sync?room=${bob}`, `/v1/sync?_pk=${bob}`]) {
      const res = await openSocket(await bearer({ sub: alice }), path);
      expect(res.status).toBe(101);
      const ws = res.webSocket!;
      ws.accept();
      const messages: any[] = [];
      ws.addEventListener("message", (e) => {
        messages.push(JSON.parse(e.data as string));
      });
      ws.send(JSON.stringify({ type: "hello", protocol: 1, lastSeq: 0 }));
      await new Promise((r) => setTimeout(r, 100));
      const page = messages.find((m) => m.type === "page");
      expect(page.records).toEqual([]);
      ws.close(1000, "done");
    }

    for (const path of [`/parties/user-sync/${bob}`, `/parties/sync/${bob}`, `/v1/sync/${bob}`]) {
      const res = await openSocket(await bearer({ sub: alice }), path);
      expect(res.status).toBe(404);
    }

    // Bob's data is still only Bob's.
    const again = await Device.connect("bob-2", bob);
    await again.sync();
    expect(again.get("space", bobSpace)?.body.name).toBe("Bob's");
    bobDevice.close();
    again.close();
  });
});
