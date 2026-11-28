import {
  createHash,
  randomBytes,
  randomUUID,
  scrypt as scryptCallback,
  timingSafeEqual,
} from "node:crypto";
import { promisify } from "node:util";
import type { DatabaseSync } from "node:sqlite";
import type { FastifyRequest } from "fastify";
import type { Session, SessionMetadata } from "./types.js";

const scrypt = promisify(scryptCallback);
const SESSION_COOKIE = "ym_session";
const MAX_BROWSER_COOKIE_DAYS = 400;

type AccountRow = {
  username: string;
  password_hash: string;
  password_salt: string;
};

type SessionRow = {
  id: string;
  expires_at: string;
  device_id: string | null;
  device_name: string | null;
  platform: string | null;
  last_seen_at: string | null;
};

export async function setAccount(
  db: DatabaseSync,
  username: string,
  password: string,
): Promise<void> {
  if (username.trim().length < 1 || username.length > 100) {
    throw new Error("Username must contain 1-100 characters");
  }
  if (password.length < 8 || password.length > 200) {
    throw new Error("Password must contain 8-200 characters");
  }
  const salt = randomBytes(16);
  const hash = (await scrypt(password, salt, 64)) as Buffer;
  const now = new Date().toISOString();
  db.prepare(
    `INSERT INTO account (id, username, password_hash, password_salt, created_at)
     VALUES (1, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       username = excluded.username,
       password_hash = excluded.password_hash,
       password_salt = excluded.password_salt,
       created_at = excluded.created_at`,
  ).run(username.trim(), hash.toString("base64"), salt.toString("base64"), now);
  db.exec("DELETE FROM sessions");
}

export async function verifyPassword(
  db: DatabaseSync,
  username: string,
  password: string,
): Promise<boolean> {
  const account = db
    .prepare("SELECT username, password_hash, password_salt FROM account WHERE id = 1")
    .get() as AccountRow | undefined;
  if (!account || account.username !== username) return false;
  const expected = Buffer.from(account.password_hash, "base64");
  const actual = (await scrypt(
    password,
    Buffer.from(account.password_salt, "base64"),
    expected.length,
  )) as Buffer;
  return expected.length === actual.length && timingSafeEqual(expected, actual);
}

export function createSession(
  db: DatabaseSync,
  sessionDays: number,
  metadata: SessionMetadata = {},
): string {
  const token = randomBytes(32).toString("base64url");
  const now = Date.now();
  const expiresAt = new Date(now + sessionDays * 86_400_000).toISOString();
  db.prepare(
    `INSERT INTO sessions
     (id, token_hash, created_at, expires_at, device_id, device_name, platform, last_seen_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    randomUUID(),
    createHash("sha256").update(token).digest("hex"),
    new Date(now).toISOString(),
    expiresAt,
    metadata.deviceId?.slice(0, 100) ?? null,
    metadata.deviceName?.slice(0, 200) ?? null,
    metadata.platform?.slice(0, 50) ?? null,
    new Date(now).toISOString(),
  );
  return token;
}

export function extendSession(
  db: DatabaseSync,
  sessionId: string,
  sessionDays: number,
): void {
  const expiresAt = new Date(Date.now() + sessionDays * 86_400_000).toISOString();
  db.prepare(
    "UPDATE sessions SET expires_at = ?, last_seen_at = ? WHERE id = ?",
  ).run(expiresAt, new Date().toISOString(), sessionId);
}

export function sessionFromToken(db: DatabaseSync, token: string): Session | null {
  const hash = createHash("sha256").update(token).digest("hex");
  const row = db
    .prepare(
      `SELECT id, expires_at, device_id, device_name, platform, last_seen_at
       FROM sessions WHERE token_hash = ?`,
    )
    .get(hash) as SessionRow | undefined;
  if (!row) return null;
  if (Date.parse(row.expires_at) <= Date.now()) {
    db.prepare("DELETE FROM sessions WHERE id = ?").run(row.id);
    return null;
  }
  return {
    id: row.id,
    expiresAt: row.expires_at,
    deviceId: row.device_id,
    deviceName: row.device_name,
    platform: row.platform,
    lastSeenAt: row.last_seen_at,
  };
}

export function touchSession(db: DatabaseSync, sessionId: string): void {
  const now = new Date();
  const staleBefore = new Date(now.getTime() - 5 * 60_000).toISOString();
  db.prepare(
    `UPDATE sessions SET last_seen_at = ?
     WHERE id = ? AND (last_seen_at IS NULL OR last_seen_at < ?)`,
  ).run(now.toISOString(), sessionId, staleBefore);
}

export function updateSessionMetadata(
  db: DatabaseSync,
  sessionId: string,
  metadata: SessionMetadata,
): void {
  db.prepare(
    `UPDATE sessions
     SET device_id = COALESCE(?, device_id),
         device_name = COALESCE(?, device_name),
         platform = COALESCE(?, platform)
     WHERE id = ?`,
  ).run(
    metadata.deviceId?.slice(0, 100) ?? null,
    metadata.deviceName?.slice(0, 200) ?? null,
    metadata.platform?.slice(0, 50) ?? null,
    sessionId,
  );
}

export function tokenFromRequest(request: FastifyRequest): string | null {
  const authorization = request.headers.authorization;
  if (authorization?.startsWith("Bearer ")) {
    return authorization.slice("Bearer ".length).trim();
  }
  return request.cookies[SESSION_COOKIE] ?? null;
}

export function sessionFromRequest(
  db: DatabaseSync,
  request: FastifyRequest,
): Session | null {
  const token = tokenFromRequest(request);
  return token ? sessionFromToken(db, token) : null;
}

export function revokeSession(db: DatabaseSync, sessionId: string): void {
  db.prepare("DELETE FROM sessions WHERE id = ?").run(sessionId);
}

export function sessionCookie(
  token: string,
  sessionDays: number,
  secure: boolean,
): {
  name: string;
  value: string;
  options: {
    path: string;
    httpOnly: boolean;
    secure: boolean;
    sameSite: "strict";
    maxAge: number;
  };
} {
  return {
    name: SESSION_COOKIE,
    value: token,
    options: {
      path: "/",
      httpOnly: true,
      secure,
      sameSite: "strict",
      maxAge: Math.min(sessionDays, MAX_BROWSER_COOKIE_DAYS) * 86_400,
    },
  };
}

export function clearSessionCookie(secure: boolean) {
  return {
    name: SESSION_COOKIE,
    value: "",
    options: {
      path: "/",
      httpOnly: true,
      secure,
      sameSite: "strict" as const,
      maxAge: 0,
    },
  };
}

