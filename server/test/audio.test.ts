import assert from "node:assert/strict";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import WebSocket from "ws";
import { createSession } from "../src/auth.js";
import { openDatabase } from "../src/db.js";
import { buildServer } from "../src/server.js";

test("authenticated microphone relay pairs once and preserves binary frames", { timeout: 8000 }, async t => {
  const dataDir = mkdtempSync(join(tmpdir(), "yeomai-audio-"));
  const db = openDatabase(dataDir);
  const desk = createSession(db, 1, {platform:"macos", deviceId:"mac"});
  const mobile = createSession(db, 1, {platform:"android", deviceId:"phone"});
  db.close();
  const app = await buildServer({config:{dataDir}});
  const clients: WebSocket[] = [];
  t.after(async () => {
    for (const ws of clients) ws.terminate();
    await app.close();
    rmSync(dataDir, {recursive:true, force:true});
  });
  const url = (await app.listen({host:"127.0.0.1",port:0})).replace("http:", "ws:") + "/ws";
  function open(token: string, target?: string) {
    const ws = new WebSocket(url, {headers:{
      Authorization: "Bearer " + token, "X-Yeomai-Audio":"1",
      ...(target ? {"X-Yeomai-Target":target} : {})
    }});
    clients.push(ws);
    return ws;
  }
  assert.equal((await once(open("invalid"), "close"))[0], 1008);
  assert.equal((await once(open(mobile), "close"))[0], 1008);
  const receiver = open(desk);
  await once(receiver,"open");
  const peer = once(receiver,"message");
  const phone = open(mobile,"mac");
  const target = once(phone,"message");
  assert.equal(JSON.parse((await peer)[0]).peer,"phone");
  assert.equal(JSON.parse((await target)[0]).peer,"mac");
  assert.equal((await once(open(mobile,"mac"), "close"))[0], 1013);
  const answer = once(phone,"message");
  receiver.send("accept");
  assert.equal((await answer)[0].toString(),"accept");
  const frame = once(receiver,"message");
  phone.send(Buffer.from([0,1,255]));
  assert.deepEqual(await frame,[Buffer.from([0,1,255]),true]);
  const closed = once(receiver,"close");
  phone.send(Buffer.alloc(5000));
  await closed;
});
