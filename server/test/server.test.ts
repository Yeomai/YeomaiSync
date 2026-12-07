import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import type { FastifyInstance } from "fastify";
import WebSocket from "ws";
import { createSession, sessionFromToken, setAccount } from "../src/auth.js";
import { openDatabase } from "../src/db.js";
import { buildServer, listenTcpProxy } from "../src/server.js";

const PNG = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
  "base64",
);

let dataDir = "";
let app: FastifyInstance;
let baseUrl = "";
let token = "";

function authHeaders(extra: Record<string, string> = {}): Record<string, string> {
  return { Authorization: `Bearer ${token}`, ...extra };
}

async function upload(id: string, body: Buffer = PNG, name = "pixel.png") {
  return fetch(`${baseUrl}/api/v1/uploads/${id}`, {
    method: "PUT",
    headers: authHeaders({
      "Content-Type": "application/octet-stream",
      "X-File-Name": encodeURIComponent(name),
    }),
    body: body as BodyInit,
  });
}

async function uploadWithToken(
  id: string,
  uploadToken: string,
  body: Buffer = PNG,
  name = "pixel.png",
) {
  return fetch(`${baseUrl}/api/v1/uploads/${id}`, {
    method: "PUT",
    headers: {
      Authorization: `Bearer ${uploadToken}`,
      "Content-Type": "application/octet-stream",
      "X-File-Name": encodeURIComponent(name),
    },
    body: body as BodyInit,
  });
}

async function tempPartFiles(directory = dataDir): Promise<string[]> {
  return (await fs.promises.readdir(path.join(directory, "tmp"))).filter((name) =>
    name.endsWith(".part"),
  );
}

async function nextEventOfType(
  next: () => Promise<Buffer>,
  type: string,
): Promise<Record<string, unknown>> {
  while (true) {
    const event = JSON.parse((await next()).toString()) as Record<string, unknown>;
    if (event.type === type) return event;
  }
}

before(async () => {
  dataDir = await fs.promises.mkdtemp(path.join(os.tmpdir(), "yeomai-sync-test-"));
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  db.close();
  app = await buildServer({
    config: {
      dataDir,
      cookieSecure: false,
      rateLimitMax: 1000,
      maxUploadBytes: 1024,
      maxMessageBytes: 4096,
    },
  });
  await app.listen({ host: "127.0.0.1", port: 0 });
  const address = app.server.address();
  assert(address && typeof address === "object");
  baseUrl = `http://127.0.0.1:${address.port}`;
  const response = await fetch(`${baseUrl}/api/v1/auth/device-login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: "owner", password: "test-password" }),
  });
  assert.equal(response.status, 200);
  token = ((await response.json()) as { token: string }).token;
});

after(async () => {
  await app.close();
  await fs.promises.rm(dataDir, { recursive: true, force: true });
});

test("web login sets an HttpOnly cookie", async () => {
  const response = await fetch(`${baseUrl}/api/v1/auth/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: "owner", password: "test-password" }),
  });
  assert.equal(response.status, 200);
  const cookie = response.headers.get("set-cookie");
  assert.match(cookie ?? "", /ym_session=/);
  assert.match(cookie ?? "", /HttpOnly/i);
  assert.match(cookie ?? "", /Max-Age=34560000/i);

  const session = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Cookie: cookie?.split(";")[0] ?? "" },
  });
  assert.equal(session.status, 200);
  assert.match(session.headers.get("set-cookie") ?? "", /Max-Age=34560000/i);
});

test("serves the UI and API under the unified gateway prefix", async () => {
  const directory = await fs.promises.mkdtemp(
    path.join(os.tmpdir(), "yeomai-sync-gateway-"),
  );
  const staticDir = path.join(directory, "ui");
  await fs.promises.mkdir(staticDir);
  await fs.promises.writeFile(path.join(staticDir, "index.html"), "<h1>gateway</h1>");
  const gatewayApp = await buildServer({
    config: {
      dataDir: path.join(directory, "data"),
      gatewayPrefix: "/app/yeomai-sync",
      port: 2501,
      staticDir,
      rateLimitMax: 1000,
    },
  });
  try {
    const health = await gatewayApp.inject({
      method: "GET",
      url: "/app/yeomai-sync/api/v1/health",
    });
    assert.equal(health.statusCode, 200);
    assert.deepEqual(health.json(), { ok: true });
    const page = await gatewayApp.inject({
      method: "GET",
      url: "/app/yeomai-sync",
    });
    assert.equal(page.statusCode, 200);
    assert.match(page.body, /gateway/);
  } finally {
    await gatewayApp.close();
    await fs.promises.rm(directory, { recursive: true, force: true });
  }
});

test("proxies direct TCP clients to the unified gateway socket", async () => {
  const directory = await fs.promises.mkdtemp(
    path.join(os.tmpdir(), "yeomai-sync-tcp-proxy-"),
  );
  const socketPath = path.join(directory, "app.sock");
  const gatewayApp = await buildServer({
    config: {
      dataDir: path.join(directory, "data"),
      gatewayPrefix: "/app/yeomai-sync",
      rateLimitMax: 1000,
    },
  });
  let proxy: Awaited<ReturnType<typeof listenTcpProxy>> | undefined;
  try {
    await gatewayApp.listen({ path: socketPath });
    proxy = await listenTcpProxy("127.0.0.1", 0, socketPath);
    const response = await fetch(
      `http://127.0.0.1:${proxy.port}/api/v1/health`,
    );
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { ok: true });
  } finally {
    await proxy?.close();
    await gatewayApp.close();
    await fs.promises.rm(directory, { recursive: true, force: true });
  }
});

test("web session cookie authenticates WebSocket connections", async () => {
  const response = await fetch(`${baseUrl}/api/v1/auth/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: "owner", password: "test-password" }),
  });
  const cookie = response.headers.get("set-cookie")?.split(";")[0];
  assert(cookie);
  const socket = new WebSocket(`${baseUrl}/ws`, {
    headers: { Cookie: cookie },
  });
  const ready = await new Promise<{ type: string }>((resolve, reject) => {
    socket.once("message", (data) => {
      resolve(JSON.parse(data.toString()) as { type: string });
    });
    socket.once("error", reject);
  });
  assert.equal(ready.type, "ready");
  await new Promise<void>((resolve) => {
    socket.once("close", () => resolve());
    socket.close();
  });
});

test("allows WebSocket upgrades forwarded by the fnOS gateway", async () => {
  const response = await fetch(`${baseUrl}/api/v1/auth/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: "owner", password: "test-password" }),
  });
  const cookie = response.headers.get("set-cookie")?.split(";")[0];
  assert(cookie);
  const socket = new WebSocket(`${baseUrl}/ws`, {
    headers: {
      Cookie: cookie,
      Origin: "https://yeomai.fnos.net",
      "X-Trim-Userid": "1000",
    },
  });
  const ready = await new Promise<{ type: string }>((resolve, reject) => {
    socket.once("message", (data) => {
      resolve(JSON.parse(data.toString()) as { type: string });
    });
    socket.once("error", reject);
  });
  assert.equal(ready.type, "ready");
  await new Promise<void>((resolve) => {
    socket.once("close", () => resolve());
    socket.close();
  });
});

test("device login is unavailable to browser origins", async () => {
  const response = await fetch(`${baseUrl}/api/v1/auth/device-login`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Origin: "https://example.com",
    },
    body: JSON.stringify({ username: "owner", password: "test-password" }),
  });
  assert.equal(response.status, 403);
});

test("rejects unauthenticated history requests", async () => {
  const response = await fetch(`${baseUrl}/api/v1/messages`);
  assert.equal(response.status, 401);
});

test("uploads original media and creates an idempotent message", async () => {
  const uploadId = randomUUID();
  const firstUpload = await upload(uploadId);
  assert.equal(firstUpload.status, 201);
  assert.deepEqual(await firstUpload.json(), {
    id: uploadId,
    name: "pixel.png",
    mime: "image/png",
    size: PNG.length,
  });

  const retryUpload = await upload(uploadId);
  assert.equal(retryUpload.status, 200);

  const messageId = randomUUID();
  const create = () =>
    fetch(`${baseUrl}/api/v1/messages`, {
      method: "POST",
      headers: authHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify({
        id: messageId,
        text: "来自另一台设备",
        attachmentIds: [uploadId],
      }),
    });
  const response = await create();
  assert.equal(response.status, 201);
  const message = (await response.json()) as {
    id: string;
    seq: number;
    text: string;
    attachments: { id: string; name: string }[];
  };
  assert.equal(message.id, messageId);
  assert.equal(message.text, "来自另一台设备");
  assert.equal(message.attachments[0].name, "pixel.png");

  const retry = await create();
  assert.equal(retry.status, 200);
  assert.equal(((await retry.json()) as { seq: number }).seq, message.seq);

  const conflict = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "POST",
    headers: authHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({
      id: messageId,
      text: "内容已经变化",
      attachmentIds: [uploadId],
    }),
  });
  assert.equal(conflict.status, 409);
  assert.equal(
    ((await conflict.json()) as { code: string }).code,
    "idempotency_conflict",
  );

  const partial = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: authHeaders({ Range: "bytes=0-7" }),
  });
  assert.equal(partial.status, 206);
  assert.equal((await partial.arrayBuffer()).byteLength, 8);

  const suffix = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: authHeaders({ Range: "bytes=-8" }),
  });
  assert.equal(suffix.status, 206);
  assert.equal((await suffix.arrayBuffer()).byteLength, 8);
  assert.match(suffix.headers.get("content-range") ?? "", new RegExp(`bytes ${PNG.length - 8}-${PNG.length - 1}/${PNG.length}`));

  const invalidRange = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: authHeaders({ Range: `bytes=${PNG.length}-` }),
  });
  assert.equal(invalidRange.status, 416);
  assert.equal((await invalidRange.text()).length, 0);

  const history = await fetch(`${baseUrl}/api/v1/messages?limit=30`, {
    headers: authHeaders(),
  });
  assert.equal(history.status, 200);
  const page = (await history.json()) as { items: { id: string }[] };
  assert.equal(page.items.at(-1)?.id, messageId);
});

test("rejects an oversized upload", async () => {
  const response = await upload(randomUUID(), Buffer.alloc(2048));
  assert.equal(response.status, 413);
  assert.deepEqual(await tempPartFiles(), []);
});

test("rejects an empty upload", async () => {
  const response = await upload(randomUUID(), Buffer.alloc(0), "empty.bin");
  assert.equal(response.status, 400);
  assert.deepEqual(await response.json(), {
    code: "empty_file",
    message: "附件内容为空",
  });
  assert.deepEqual(await tempPartFiles(), []);
});

test("removes orphaned temporary parts during startup", async () => {
  const directory = await fs.promises.mkdtemp(
    path.join(os.tmpdir(), "yeomai-sync-orphan-"),
  );
  await fs.promises.mkdir(path.join(directory, "tmp"), { recursive: true });
  const stalePath = path.join(directory, "tmp", "stale.part");
  await fs.promises.writeFile(stalePath, "partial");
  const old = new Date(Date.now() - 2 * 60 * 60 * 1000);
  await fs.promises.utimes(stalePath, old, old);
  const orphanApp = await buildServer({
    config: { dataDir: directory, rateLimitMax: 1000 },
  });
  try {
    await orphanApp.ready();
    await assert.rejects(fs.promises.stat(stalePath), { code: "ENOENT" });
  } finally {
    await orphanApp.close();
    await fs.promises.rm(directory, { recursive: true, force: true });
  }
});

test("trusts only the local proxy hop for client IPs", async () => {
  const directory = await fs.promises.mkdtemp(
    path.join(os.tmpdir(), "yeomai-sync-proxy-"),
  );
  const db = openDatabase(directory);
  await setAccount(db, "proxy-owner", "test-password");
  db.close();
  const proxyApp = await buildServer({
    config: {
      dataDir: directory,
      cookieSecure: false,
      trustProxy: "loopback",
      rateLimitMax: 1000,
    },
  });
  try {
    await proxyApp.listen({ host: "127.0.0.1", port: 0 });
    const address = proxyApp.server.address();
    assert(address && typeof address === "object");
    const url = `http://127.0.0.1:${address.port}/api/v1/auth/device-login`;
    const statuses: number[] = [];
    for (let index = 0; index < 6; index += 1) {
      const response = await fetch(url, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "X-Forwarded-For": `198.51.100.${index}, 203.0.113.7`,
        },
        body: JSON.stringify({
          username: "proxy-owner",
          password: "test-password",
        }),
      });
      statuses.push(response.status);
    }
    assert.deepEqual(statuses, [200, 200, 200, 200, 200, 429]);
  } finally {
    await proxyApp.close();
    await fs.promises.rm(directory, { recursive: true, force: true });
  }
});

test("accepts arbitrary files but serves unknown types as attachments", async () => {
  const uploadId = randomUUID();
  const response = await upload(
    uploadId,
    Buffer.from("plain text that must never be served as media"),
    "notes.txt",
  );
  assert.equal(response.status, 201);
  assert.equal(
    ((await response.json()) as { mime: string }).mime,
    "application/octet-stream",
  );

  const messageId = randomUUID();
  const created = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "POST",
    headers: authHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ id: messageId, text: "", attachmentIds: [uploadId] }),
  });
  assert.equal(created.status, 201);

  const download = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: authHeaders(),
  });
  assert.equal(download.status, 200);
  assert.match(
    download.headers.get("content-disposition") ?? "",
    /^attachment;/,
  );
});

test("sends realtime events and deletes media globally", async () => {
  const updates: Buffer[] = [];
  const waiters: ((value: Buffer) => void)[] = [];
  const nextUpdate = async (): Promise<Buffer> => {
    if (updates.length > 0) return updates.shift()!;
    return new Promise((resolve) => waiters.push(resolve));
  };
  const socket = new WebSocket(`${baseUrl}/ws`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  socket.on("message", (data) => {
    const update = Buffer.from(data as Buffer);
    const waiter = waiters.shift();
    if (waiter) {
      waiter(update);
    } else {
      updates.push(update);
    }
  });
  await new Promise<void>((resolve, reject) => {
    socket.once("open", resolve);
    socket.once("error", reject);
  });
  const ready = await nextUpdate();
  assert.equal(
    (JSON.parse(ready.toString()) as { type: string }).type,
    "ready",
  );

  const uploadId = randomUUID();
  assert.equal((await upload(uploadId)).status, 201);
  const messageId = randomUUID();
  const created = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "POST",
    headers: authHeaders({ "Content-Type": "application/json" }),
    body: JSON.stringify({ id: messageId, text: "", attachmentIds: [uploadId] }),
  });
  assert.equal(created.status, 201);
  const event = await nextEventOfType(nextUpdate, "message.created");
  assert.equal(event.type, "message.created");

  const deleted = await fetch(`${baseUrl}/api/v1/messages/${messageId}`, {
    method: "DELETE",
    headers: authHeaders(),
  });
  assert.equal(deleted.status, 204);
  const file = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: authHeaders(),
  });
  assert.equal(file.status, 404);
  socket.close();
});

test("serves history with stable cursors", async () => {
  const page = await fetch(`${baseUrl}/api/v1/messages?after=0&limit=30`, {
    headers: authHeaders(),
  });
  assert.equal(page.status, 200);
  const body = (await page.json()) as {
    items: { seq: number }[];
    hasMore: boolean;
  };
  assert(Array.isArray(body.items));
  assert.equal(typeof body.hasMore, "boolean");
});

test("searches message text and attachment names with paging", async () => {
  const createMessage = async (text: string, attachmentIds: string[] = []) => {
    const response = await fetch(`${baseUrl}/api/v1/messages`, {
      method: "POST",
      headers: authHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify({
        id: randomUUID(),
        text,
        attachmentIds,
      }),
    });
    assert.equal(response.status, 201);
    return (await response.json()) as { id: string; seq: number };
  };

  const first = await createMessage("searchable alpha");
  const second = await createMessage("searchable beta");
  const uploadId = randomUUID();
  assert.equal((await upload(uploadId, PNG, "季度报告.png")).status, 201);
  const attachmentMessage = await createMessage("", [uploadId]);
  await createMessage("unrelated");

  const textPageResponse = await fetch(
    `${baseUrl}/api/v1/messages?q=searchable&limit=1`,
    { headers: authHeaders() },
  );
  assert.equal(textPageResponse.status, 200);
  const textPage = (await textPageResponse.json()) as {
    items: { id: string; seq: number }[];
    hasMore: boolean;
  };
  assert.equal(textPage.items.length, 1);
  assert.equal(textPage.items[0].id, second.id);
  assert.equal(textPage.hasMore, true);

  const olderPageResponse = await fetch(
    `${baseUrl}/api/v1/messages?q=searchable&limit=1&before=${second.seq}`,
    { headers: authHeaders() },
  );
  assert.equal(olderPageResponse.status, 200);
  const olderPage = (await olderPageResponse.json()) as {
    items: { id: string }[];
    hasMore: boolean;
  };
  assert.deepEqual(
    olderPage.items.map((message) => message.id),
    [first.id],
  );
  assert.equal(olderPage.hasMore, false);

  const attachmentPageResponse = await fetch(
    `${baseUrl}/api/v1/messages?q=${encodeURIComponent("季度报告")}`,
    { headers: authHeaders() },
  );
  assert.equal(attachmentPageResponse.status, 200);
  const attachmentPage = (await attachmentPageResponse.json()) as {
    items: { id: string }[];
  };
  assert.deepEqual(
    attachmentPage.items.map((message) => message.id),
    [attachmentMessage.id],
  );

  const emptyQueryResponse = await fetch(
    `${baseUrl}/api/v1/messages?q=${encodeURIComponent("  ")}`,
    { headers: authHeaders() },
  );
  assert.equal(emptyQueryResponse.status, 400);

  const repeatedQueryResponse = await fetch(
    `${baseUrl}/api/v1/messages?q=first&q=second`,
    { headers: authHeaders() },
  );
  assert.equal(repeatedQueryResponse.status, 400);
});

test("resetting the account revokes existing sessions", async () => {
  const db = openDatabase(dataDir);
  const existingToken = createSession(db, 30);
  assert(sessionFromToken(db, existingToken));
  await setAccount(db, "owner", "test-password");
  assert.equal(sessionFromToken(db, existingToken), null);
  db.close();
});

test("account update replaces the current session and revokes the old token", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const oldToken = createSession(db, 30);
  db.close();

  const response = await fetch(`${baseUrl}/api/v1/auth/account`, {
    method: "PUT",
    headers: {
      Authorization: `Bearer ${oldToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      username: "owner-updated",
      currentPassword: "test-password",
      newPassword: "updated-password",
    }),
  });
  assert.equal(response.status, 200);
  const body = (await response.json()) as { username: string; token: string };
  assert.equal(body.username, "owner-updated");
  assert(body.token);

  const oldSession = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Authorization: `Bearer ${oldToken}` },
  });
  assert.equal(oldSession.status, 401);
  const newSession = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Authorization: `Bearer ${body.token}` },
  });
  assert.equal(newSession.status, 200);

  const restore = openDatabase(dataDir);
  await setAccount(restore, "owner", "test-password");
  restore.close();
});

test("lists device sessions and revokes only the selected device", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const currentToken = createSession(db, 30, {
    deviceId: "device-current",
    deviceName: "Current Mac",
    platform: "macos",
  });
  const otherToken = createSession(db, 30, {
    deviceId: "device-other",
    deviceName: "Other Windows",
    platform: "windows",
  });
  db.close();

  const events: Buffer[] = [];
  const waiters: ((value: Buffer) => void)[] = [];
  const socket = new WebSocket(`${baseUrl}/ws`, {
    headers: { Authorization: `Bearer ${otherToken}` },
  });
  socket.on("message", (data) => {
    const event = Buffer.from(data as Buffer);
    const waiter = waiters.shift();
    if (waiter) waiter(event);
    else events.push(event);
  });
  const nextEvent = async (): Promise<Buffer> => {
    if (events.length > 0) return events.shift()!;
    return new Promise((resolve) => waiters.push(resolve));
  };
  await new Promise<void>((resolve, reject) => {
    socket.once("open", resolve);
    socket.once("error", reject);
  });
  assert.equal(
    (JSON.parse((await nextEvent()).toString()) as { type: string }).type,
    "ready",
  );

  const list = await fetch(`${baseUrl}/api/v1/auth/sessions`, {
    headers: { Authorization: `Bearer ${currentToken}` },
  });
  assert.equal(list.status, 200);
  const sessions = (await list.json()) as {
    items: {
      id: string;
      deviceName: string;
      current: boolean;
      online: boolean;
    }[];
  };
  assert.equal(sessions.items[0].current, true);
  const other = sessions.items.find((item) => item.deviceName === "Other Windows");
  assert(other);
  assert.equal(other.online, true);

  const revoked = await fetch(`${baseUrl}/api/v1/auth/sessions/${other.id}`, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${currentToken}` },
  });
  assert.equal(revoked.status, 204);
  await nextEventOfType(nextEvent, "session.revoked");
  const otherSession = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Authorization: `Bearer ${otherToken}` },
  });
  assert.equal(otherSession.status, 401);

  const currentSession = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Authorization: `Bearer ${currentToken}` },
  });
  assert.equal(currentSession.status, 200);
  socket.close();
});

test("manages nested favorites and preserves them when clearing messages", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const favoriteToken = createSession(db, 30);
  db.close();
  const headers = {
    Authorization: `Bearer ${favoriteToken}`,
    "Content-Type": "application/json",
  };

  const rootResponse = await fetch(`${baseUrl}/api/v1/favorite-folders`, {
    method: "POST",
    headers,
    body: JSON.stringify({ name: "项目" }),
  });
  assert.equal(rootResponse.status, 201);
  const root = (await rootResponse.json()) as {
    id: string;
    name: string;
    parentId: string | null;
  };
  assert.equal(root.parentId, null);

  const childResponse = await fetch(`${baseUrl}/api/v1/favorite-folders`, {
    method: "POST",
    headers,
    body: JSON.stringify({ name: "灵感", parentId: root.id }),
  });
  assert.equal(childResponse.status, 201);
  const child = (await childResponse.json()) as {
    id: string;
    parentId: string | null;
  };
  assert.equal(child.parentId, root.id);

  const duplicate = await fetch(`${baseUrl}/api/v1/favorite-folders`, {
    method: "POST",
    headers,
    body: JSON.stringify({ name: "灵感", parentId: root.id }),
  });
  assert.equal(duplicate.status, 409);

  const renamed = await fetch(
    `${baseUrl}/api/v1/favorite-folders/${child.id}`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({ name: "灵感归档" }),
    },
  );
  assert.equal(renamed.status, 200);
  assert.equal(((await renamed.json()) as { name: string }).name, "灵感归档");

  const uploadId = randomUUID();
  assert.equal(
    (await uploadWithToken(uploadId, favoriteToken, PNG, "keep.png")).status,
    201,
  );
  const favoriteMessageId = randomUUID();
  const favoriteMessage = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "POST",
    headers,
    body: JSON.stringify({
      id: favoriteMessageId,
      text: "保留的收藏",
      attachmentIds: [uploadId],
    }),
  });
  assert.equal(favoriteMessage.status, 201);

  const ordinaryMessageId = randomUUID();
  assert.equal(
    (
      await fetch(`${baseUrl}/api/v1/messages`, {
        method: "POST",
        headers,
        body: JSON.stringify({
          id: ordinaryMessageId,
          text: "普通消息",
          attachmentIds: [],
        }),
      })
    ).status,
    201,
  );

  const favorite = await fetch(
    `${baseUrl}/api/v1/messages/${favoriteMessageId}/favorite`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({ folderId: root.id }),
    },
  );
  assert.equal(favorite.status, 200);
  assert.equal(
    (
      await fetch(`${baseUrl}/api/v1/messages/${ordinaryMessageId}/favorite`, {
        method: "PUT",
        headers,
        body: JSON.stringify({ folderId: child.id }),
      })
    ).status,
    200,
  );

  const snapshotResponse = await fetch(`${baseUrl}/api/v1/favorites`, {
    headers,
  });
  assert.equal(snapshotResponse.status, 200);
  const snapshot = (await snapshotResponse.json()) as {
    folders: { id: string; name: string; parentId: string | null }[];
    items: { folderId: string; message: { id: string } }[];
  };
  assert.equal(snapshot.folders.length, 2);
  assert.equal(snapshot.items.length, 2);
  assert.equal(
    snapshot.items.find((item) => item.message.id === favoriteMessageId)
      ?.folderId,
    root.id,
  );

  const moved = await fetch(
    `${baseUrl}/api/v1/messages/${favoriteMessageId}/favorite`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({ folderId: child.id }),
    },
  );
  assert.equal(moved.status, 200);
  const movedBack = await fetch(
    `${baseUrl}/api/v1/messages/${favoriteMessageId}/favorite`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({ folderId: root.id }),
    },
  );
  assert.equal(movedBack.status, 200);

  const deletedChild = await fetch(
    `${baseUrl}/api/v1/favorite-folders/${child.id}`,
    {
      method: "DELETE",
      headers: { Authorization: `Bearer ${favoriteToken}` },
    },
  );
  assert.equal(deletedChild.status, 204);
  const afterChildDelete = await fetch(`${baseUrl}/api/v1/favorites`, {
    headers,
  });
  const afterChildSnapshot = (await afterChildDelete.json()) as {
    folders: { id: string }[];
    items: { folderId: string; message: { id: string } }[];
  };
  assert.deepEqual(
    afterChildSnapshot.folders.map((folder) => folder.id),
    [root.id],
  );
  assert.deepEqual(
    afterChildSnapshot.items.map((item) => item.message.id),
    [favoriteMessageId],
  );

  const cleared = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${favoriteToken}` },
  });
  assert.equal(cleared.status, 204);
  const history = await fetch(`${baseUrl}/api/v1/messages`, {
    headers: { Authorization: `Bearer ${favoriteToken}` },
  });
  const historyBody = (await history.json()) as {
    items: { id: string }[];
  };
  assert.deepEqual(
    historyBody.items.map((message) => message.id),
    [favoriteMessageId],
  );
  const preservedFile = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: { Authorization: `Bearer ${favoriteToken}` },
  });
  assert.equal(preservedFile.status, 200);

  const deletedMessage = await fetch(
    `${baseUrl}/api/v1/messages/${favoriteMessageId}`,
    {
      method: "DELETE",
      headers: { Authorization: `Bearer ${favoriteToken}` },
    },
  );
  assert.equal(deletedMessage.status, 204);
  const emptyFavorites = await fetch(`${baseUrl}/api/v1/favorites`, {
    headers: { Authorization: `Bearer ${favoriteToken}` },
  });
  assert.deepEqual(
    ((await emptyFavorites.json()) as { items: unknown[] }).items,
    [],
  );
  const deletedFile = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: { Authorization: `Bearer ${favoriteToken}` },
  });
  assert.equal(deletedFile.status, 404);

  const deletedRoot = await fetch(
    `${baseUrl}/api/v1/favorite-folders/${root.id}`,
    {
      method: "DELETE",
      headers: { Authorization: `Bearer ${favoriteToken}` },
    },
  );
  assert.equal(deletedRoot.status, 204);

  const defaultMessageId = randomUUID();
  assert.equal(
    (
      await fetch(`${baseUrl}/api/v1/messages`, {
        method: "POST",
        headers,
        body: JSON.stringify({
          id: defaultMessageId,
          text: "默认收藏",
          attachmentIds: [],
        }),
      })
    ).status,
    201,
  );
  const defaultFavorite = await fetch(
    `${baseUrl}/api/v1/messages/${defaultMessageId}/favorite`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({}),
    },
  );
  assert.equal(defaultFavorite.status, 200);
  assert.equal(
    ((await defaultFavorite.json()) as { folderId: string }).folderId,
    "00000000-0000-4000-8000-000000000001",
  );
  const deleteDefaultMessage = await fetch(
    `${baseUrl}/api/v1/messages/${defaultMessageId}`,
    {
      method: "DELETE",
      headers: { Authorization: `Bearer ${favoriteToken}` },
    },
  );
  assert.equal(deleteDefaultMessage.status, 204);
});

test("clears all messages and files without deleting the account or session", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const clearToken = createSession(db, 30);
  db.close();

  const uploadId = randomUUID();
  assert.equal((await uploadWithToken(uploadId, clearToken)).status, 201);
  const orphanUploadId = randomUUID();
  assert.equal((await uploadWithToken(orphanUploadId, clearToken)).status, 201);
  const messageId = randomUUID();
  const created = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${clearToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ id: messageId, text: "clear me", attachmentIds: [uploadId] }),
  });
  assert.equal(created.status, 201);

  const cleared = await fetch(`${baseUrl}/api/v1/messages`, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${clearToken}` },
  });
  assert.equal(cleared.status, 204);

  const history = await fetch(`${baseUrl}/api/v1/messages`, {
    headers: { Authorization: `Bearer ${clearToken}` },
  });
  assert.deepEqual((await history.json()) as { items: unknown[] }, {
    items: [],
    hasMore: false,
  });
  const file = await fetch(`${baseUrl}/api/v1/files/${uploadId}`, {
    headers: { Authorization: `Bearer ${clearToken}` },
  });
  assert.equal(file.status, 404);
  const session = await fetch(`${baseUrl}/api/v1/auth/session`, {
    headers: { Authorization: `Bearer ${clearToken}` },
  });
  assert.equal(session.status, 200);
});

test("registers account devices and exposes their online state", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const senderId = randomUUID();
  const receiverId = randomUUID();
  const senderToken = createSession(db, 30, {
    deviceId: senderId,
    deviceName: "Test Mac",
    platform: "macos",
  });
  const receiverToken = createSession(db, 30, {
    deviceId: receiverId,
    deviceName: "Test Phone",
    platform: "ios",
  });
  db.close();
  const senderHeaders = {
    Authorization: `Bearer ${senderToken}`,
    "Content-Type": "application/json",
  };
  const receiverHeaders = {
    Authorization: `Bearer ${receiverToken}`,
    "Content-Type": "application/json",
  };
  const publicKey = Buffer.alloc(32, 7).toString("base64url");
  const registered = await fetch(`${baseUrl}/api/v1/devices/self`, {
    method: "PUT",
    headers: senderHeaders,
    body: JSON.stringify({
      deviceId: senderId,
      name: "Test Mac",
      platform: "macos",
      publicKey,
      keyGeneration: 1,
    }),
  });
  assert.equal(registered.status, 200);
  assert.equal(
    (
      await fetch(`${baseUrl}/api/v1/devices/self`, {
        method: "PUT",
        headers: receiverHeaders,
        body: JSON.stringify({
          deviceId: receiverId,
          name: "Test Phone",
          platform: "ios",
          publicKey: Buffer.alloc(32, 8).toString("base64url"),
          keyGeneration: 1,
        }),
      })
    ).status,
    200,
  );
  const invalid = await fetch(`${baseUrl}/api/v1/devices/self`, {
    method: "PUT",
    headers: senderHeaders,
    body: JSON.stringify({
      deviceId: randomUUID(),
      publicKey,
      keyGeneration: 1,
    }),
  });
  assert.equal(invalid.status, 403);
  const response = await fetch(`${baseUrl}/api/v1/devices`, {
    headers: senderHeaders,
  });
  assert.equal(response.status, 200);
  const body = (await response.json()) as {
    items: {
      id: string;
      current: boolean;
      online: boolean;
      publicKey: string | null;
    }[];
  };
  assert.equal(body.items.length, 2);
  const sender = body.items.find((item) => item.id === senderId);
  assert.equal(sender?.current, true);
  assert.equal(sender?.online, false);
  assert.equal(sender?.publicKey, publicKey);
});

test("creates, updates, searches and deletes direct transfer metadata", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const senderId = randomUUID();
  const receiverId = randomUUID();
  const senderToken = createSession(db, 30, {
    deviceId: senderId,
    deviceName: "Direct Mac",
    platform: "macos",
  });
  const receiverToken = createSession(db, 30, {
    deviceId: receiverId,
    deviceName: "Direct Phone",
    platform: "ios",
  });
  db.close();
  const headersFor = (value: string) => ({
    Authorization: `Bearer ${value}`,
    "Content-Type": "application/json",
  });
  const headers = headersFor(senderToken);
  const receiverHeaders = headersFor(receiverToken);
  for (const [deviceId, name, platform] of [
    [senderId, "Direct Mac", "macos"],
    [receiverId, "Direct Phone", "ios"],
  ] as const) {
    const registered = await fetch(`${baseUrl}/api/v1/devices/self`, {
      method: "PUT",
      headers: deviceId === senderId ? headers : receiverHeaders,
      body: JSON.stringify({
        deviceId,
        name,
        platform,
        publicKey: Buffer.alloc(32, deviceId === senderId ? 1 : 2).toString(
          "base64url",
        ),
        keyGeneration: 1,
      }),
    });
    assert.equal(registered.status, 200);
  }
  const transferId = randomUUID();
  const fileId = randomUUID();
  const file = {
    id: fileId,
    name: "局域网报告.pdf",
    mime: "application/pdf",
    size: 12,
    sha256: "a".repeat(64),
  };
  const create = () =>
    fetch(`${baseUrl}/api/v1/direct-transfers`, {
      method: "POST",
      headers,
      body: JSON.stringify({
        transferId,
        recipientDeviceId: receiverId,
        status: "waiting",
        text: "局域网文字消息",
        files: [file],
      }),
    });
  const createdResponse = await create();
  assert.equal(createdResponse.status, 201);
  const created = (await createdResponse.json()) as {
    id: string;
    kind: string;
    directTransfer: {
      status: string;
      sender: { id: string };
      recipient: { id: string };
      text: string;
      files: { name: string }[];
    };
  };
  assert.equal(created.kind, "lan_transfer");
  assert.equal(created.directTransfer.sender.id, senderId);
  assert.equal(created.directTransfer.recipient.id, receiverId);
  assert.equal(created.directTransfer.text, "局域网文字消息");
  assert.equal(created.directTransfer.files[0].name, file.name);
  assert.equal((await create()).status, 200);
  const textOnly = await fetch(`${baseUrl}/api/v1/direct-transfers`, {
    method: "POST",
    headers,
    body: JSON.stringify({
      transferId: randomUUID(),
      recipientDeviceId: receiverId,
      status: "waiting",
      text: "仅文字",
      files: [],
    }),
  });
  assert.equal(textOnly.status, 201);
  const forbidden = await fetch(
    `${baseUrl}/api/v1/direct-transfers/${transferId}`,
    {
      method: "PATCH",
      headers: receiverHeaders,
      body: JSON.stringify({ status: "transferring" }),
    },
  );
  assert.equal(forbidden.status, 403);

  const transferring = await fetch(
    `${baseUrl}/api/v1/direct-transfers/${transferId}`,
    {
      method: "PATCH",
      headers,
      body: JSON.stringify({ status: "transferring" }),
    },
  );
  assert.equal(transferring.status, 200);
  const verifying = await fetch(
    `${baseUrl}/api/v1/direct-transfers/${transferId}`,
    {
      method: "PATCH",
      headers,
      body: JSON.stringify({ status: "verifying" }),
    },
  );
  assert.equal(verifying.status, 200);
  const completed = await fetch(
    `${baseUrl}/api/v1/direct-transfers/${transferId}`,
    {
      method: "PATCH",
      headers,
      body: JSON.stringify({ status: "completed" }),
    },
  );
  assert.equal(completed.status, 200);
  assert.equal(
    ((await completed.json()) as { directTransfer: { status: string } })
      .directTransfer.status,
    "completed",
  );
  const invalid = await fetch(
    `${baseUrl}/api/v1/direct-transfers/${transferId}`,
    {
      method: "PATCH",
      headers,
      body: JSON.stringify({ status: "failed" }),
    },
  );
  assert.equal(invalid.status, 409);

  const search = await fetch(
    `${baseUrl}/api/v1/messages?q=${encodeURIComponent("局域网报告")}`,
    { headers },
  );
  assert.equal(search.status, 200);
  const searchBody = (await search.json()) as {
    items: { id: string; kind: string }[];
  };
  assert.equal(searchBody.items[0].id, transferId);
  assert.equal(searchBody.items[0].kind, "lan_transfer");

  const deleted = await fetch(`${baseUrl}/api/v1/messages/${transferId}`, {
    method: "DELETE",
    headers: { Authorization: `Bearer ${senderToken}` },
  });
  assert.equal(deleted.status, 204);
  const missing = await fetch(`${baseUrl}/api/v1/messages?q=${encodeURIComponent("局域网报告")}`, {
    headers,
  });
  assert.deepEqual(
    ((await missing.json()) as { items: unknown[] }).items,
    [],
  );
});

test("favoriting a completed direct transfer uploads and converts it to a shared message", async () => {
  const db = openDatabase(dataDir);
  await setAccount(db, "owner", "test-password");
  const senderId = randomUUID();
  const senderToken = createSession(db, 30, {
    deviceId: senderId,
    deviceName: "Archive Mac",
    platform: "macos",
  });
  const recipientId = randomUUID();
  const recipientToken = createSession(db, 30, {
    deviceId: recipientId,
    deviceName: "Archive Phone",
    platform: "ios",
  });
  db.close();
  const transferId = randomUUID();
  const fileId = randomUUID();
  const senderHeaders = { Authorization: `Bearer ${senderToken}` };
  const headers = {
    ...senderHeaders,
    "Content-Type": "application/json",
  };
  const registered = await fetch(`${baseUrl}/api/v1/devices/self`, {
    method: "PUT",
    headers,
    body: JSON.stringify({
      deviceId: senderId,
      name: "Archive Mac",
      platform: "macos",
      publicKey: Buffer.alloc(32, 7).toString("base64url"),
      keyGeneration: 1,
    }),
  });
  assert.equal(registered.status, 200);
  const recipientRegistered = await fetch(`${baseUrl}/api/v1/devices/self`, {
    method: "PUT",
    headers: {
      Authorization: `Bearer ${recipientToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      deviceId: recipientId,
      name: "Archive Phone",
      platform: "ios",
      publicKey: Buffer.alloc(32, 8).toString("base64url"),
      keyGeneration: 1,
    }),
  });
  assert.equal(recipientRegistered.status, 200);
  const create = await fetch(`${baseUrl}/api/v1/direct-transfers`, {
    method: "POST",
    headers,
    body: JSON.stringify({
      transferId,
      recipientDeviceId: recipientId,
      status: "waiting",
      text: "永久收藏的直传文件",
      files: [
        {
          id: fileId,
          name: "favorite-transfer.png",
          mime: "image/png",
          size: PNG.length,
          sha256: createHash("sha256").update(PNG).digest("hex"),
        },
      ],
    }),
  });
  if (create.status !== 201) {
    assert.fail(`direct transfer create failed: ${create.status} ${await create.text()}`);
  }
  await create.arrayBuffer();

  for (const status of ["transferring", "verifying", "completed"]) {
    const updated = await fetch(
      `${baseUrl}/api/v1/direct-transfers/${transferId}`,
      {
        method: "PATCH",
        headers,
        body: JSON.stringify({ status }),
      },
    );
    assert.equal(updated.status, 200);
    await updated.arrayBuffer();
  }
  const uploaded = await uploadWithToken(
    fileId,
    senderToken,
    PNG,
    "favorite-transfer.png",
  );
  assert.equal(uploaded.status, 201);
  await uploaded.arrayBuffer();

  const favorite = await fetch(
    `${baseUrl}/api/v1/messages/${transferId}/favorite`,
    {
      method: "PUT",
      headers,
      body: JSON.stringify({ attachmentIds: [fileId] }),
    },
  );
  assert.equal(favorite.status, 200);
  const favoriteBody = (await favorite.json()) as {
    message: {
      id: string;
      kind: string;
      text: string;
      attachments: { id: string; name: string }[];
      directTransfer?: unknown;
    };
  };
  assert.equal(favoriteBody.message.id, transferId);
  assert.equal(favoriteBody.message.kind, "shared");
  assert.equal(favoriteBody.message.text, "永久收藏的直传文件");
  assert.equal(favoriteBody.message.attachments[0].id, fileId);
  assert.equal(favoriteBody.message.attachments[0].name, "favorite-transfer.png");
  assert.equal(favoriteBody.message.directTransfer, undefined);

  const favorites = await fetch(`${baseUrl}/api/v1/favorites`, {
    headers: senderHeaders,
  });
  const favoriteSnapshot = (await favorites.json()) as {
    items: {
      message: { id: string; kind: string; attachments: { id: string }[] };
    }[];
  };
  const archived = favoriteSnapshot.items.find(
    (item) => item.message.id === transferId,
  );
  assert.equal(archived?.message.kind, "shared");
  assert.equal(archived?.message.attachments[0].id, fileId);

  const download = await fetch(`${baseUrl}/api/v1/files/${fileId}`, {
    headers: senderHeaders,
  });
  assert.equal(download.status, 200);
  assert.deepEqual(Buffer.from(await download.arrayBuffer()), PNG);
});

