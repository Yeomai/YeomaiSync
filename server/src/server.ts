import fs from "node:fs";
import path from "node:path";
import type { Readable } from "node:stream";
import { createHash, randomUUID } from "node:crypto";
import Fastify from "fastify";
import cookie from "@fastify/cookie";
import helmet from "@fastify/helmet";
import rateLimit from "@fastify/rate-limit";
import staticFiles from "@fastify/static";
import websocket from "@fastify/websocket";
import { fileTypeFromFile } from "file-type";
import type { DatabaseSync } from "node:sqlite";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { WebSocket } from "ws";
import {
  clearSessionCookie,
  createSession,
  extendSession,
  revokeSession,
  sessionCookie,
  sessionFromRequest,
  sessionFromToken,
  setAccount,
  touchSession,
  tokenFromRequest,
  updateSessionMetadata,
  verifyPassword,
} from "./auth.js";
import { loadConfig, type Config } from "./config.js";
import { openDatabase } from "./db.js";
import { ApiError, sendError } from "./errors.js";
import type {
  Attachment,
  Message,
  SessionMetadata,
  UploadRecord,
} from "./types.js";

type AttachmentRow = {
  attachment_id: string;
  original_name: string;
  mime: string;
  size: number;
};

type MessageRow = {
  id: string;
  seq: number;
  text: string;
  created_at: string;
};

type FavoriteFolderRow = {
  id: string;
  name: string;
  parent_id: string | null;
  created_at: string;
};

type BuildOptions = {
  config?: Partial<Config>;
  logger?: boolean;
};

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DEFAULT_FAVORITE_FOLDER_ID = "00000000-0000-4000-8000-000000000001";
const UPLOAD_COLUMNS =
  "id, original_name AS originalName, mime, size, stored_name AS storedName, sha256, status, created_at AS createdAt";

function assertUuid(value: unknown, field: string): string {
  if (typeof value !== "string" || !UUID_PATTERN.test(value)) {
    throw new ApiError(400, "invalid_id", `${field} 必须是 UUID`);
  }
  return value.toLowerCase();
}

function decodeFileName(value: string | undefined): string {
  let decoded = "未命名附件";
  if (value) {
    try {
      decoded = decodeURIComponent(value);
    } catch {
      decoded = value;
    }
  }
  return path
    .basename(decoded)
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .slice(0, 255) || "未命名附件";
}

function messageFromRow(db: DatabaseSync, row: MessageRow): Message {
  const attachments = db
    .prepare(
      `SELECT a.id AS attachment_id, a.original_name, a.mime, a.size
       FROM message_attachments ma
       JOIN uploads a ON a.id = ma.attachment_id
       WHERE ma.message_seq = ?
       ORDER BY ma.position ASC`,
    )
    .all(row.seq) as AttachmentRow[];
  return {
    id: row.id,
    seq: Number(row.seq),
    text: row.text,
    attachments: attachments.map(
      (attachment): Attachment => ({
        id: attachment.attachment_id,
        name: attachment.original_name,
        mime: attachment.mime,
        size: Number(attachment.size),
      }),
    ),
    createdAt: row.created_at,
  };
}

function getMessageById(db: DatabaseSync, id: string): Message | null {
  const row = db
    .prepare("SELECT id, seq, text, created_at FROM messages WHERE id = ?")
    .get(id) as MessageRow | undefined;
  return row ? messageFromRow(db, row) : null;
}

function getMessageBySeq(db: DatabaseSync, seq: number): Message {
  const row = db
    .prepare("SELECT id, seq, text, created_at FROM messages WHERE seq = ?")
    .get(seq) as MessageRow;
  return messageFromRow(db, row);
}

function listMessages(
  db: DatabaseSync,
  limit: number,
  before?: number,
  after?: number,
): { items: Message[]; hasMore: boolean } {
  let rows: MessageRow[];
  if (before != null) {
    rows = db
      .prepare(
        "SELECT id, seq, text, created_at FROM messages WHERE seq < ? ORDER BY seq DESC LIMIT ?",
      )
      .all(before, limit + 1) as MessageRow[];
    const hasMore = rows.length > limit;
    rows = rows.slice(0, limit).reverse();
    return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
  }
  if (after != null) {
    rows = db
      .prepare(
        "SELECT id, seq, text, created_at FROM messages WHERE seq > ? ORDER BY seq ASC LIMIT ?",
      )
      .all(after, limit + 1) as MessageRow[];
    const hasMore = rows.length > limit;
    rows = rows.slice(0, limit);
    return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
  }
  rows = db
    .prepare("SELECT id, seq, text, created_at FROM messages ORDER BY seq DESC LIMIT ?")
    .all(limit + 1) as MessageRow[];
  const hasMore = rows.length > limit;
  rows = rows.slice(0, limit).reverse();
  return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
}

function searchMessages(
  db: DatabaseSync,
  query: string,
  limit: number,
  before?: number,
): { items: Message[]; hasMore: boolean } {
  // shortcut: this scans the single-account timeline; upgrade to FTS5 if it grows very large.
  let sql = `
    SELECT m.id, m.seq, m.text, m.created_at
    FROM messages m
    WHERE (
      instr(lower(m.text), lower(?)) > 0
      OR EXISTS (
        SELECT 1
        FROM message_attachments ma
        JOIN uploads a ON a.id = ma.attachment_id
        WHERE ma.message_seq = m.seq
          AND instr(lower(a.original_name), lower(?)) > 0
      )
    )`;
  const parameters: (string | number)[] = [query, query];
  if (before != null) {
    sql += " AND m.seq < ?";
    parameters.push(before);
  }
  sql += " ORDER BY m.seq DESC LIMIT ?";
  parameters.push(limit + 1);
  let rows = db.prepare(sql).all(...parameters) as MessageRow[];
  const hasMore = rows.length > limit;
  rows = rows.slice(0, limit).reverse();
  return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
}

function listFavoriteFolders(db: DatabaseSync): FavoriteFolderRow[] {
  return db
    .prepare(
      `SELECT id, name, parent_id, created_at
       FROM favorite_folders
       ORDER BY created_at ASC, name COLLATE NOCASE ASC`,
    )
    .all() as FavoriteFolderRow[];
}

function listFavorites(db: DatabaseSync) {
  const rows = db
    .prepare(
      `SELECT m.id, m.seq, m.text, m.created_at,
              f.folder_id, f.created_at AS favorite_created_at
       FROM message_favorites f
       JOIN messages m ON m.seq = f.message_seq
       ORDER BY m.seq DESC`,
    )
    .all() as (MessageRow & {
    folder_id: string;
    favorite_created_at: string;
  })[];
  return {
    folders: listFavoriteFolders(db).map(favoriteFolderFromRow),
    items: rows.map((row) => ({
      folderId: row.folder_id,
      createdAt: row.favorite_created_at,
      message: messageFromRow(db, row),
    })),
  };
}

function favoriteFolderFromRow(row: FavoriteFolderRow) {
  return {
    id: row.id,
    name: row.name,
    parentId: row.parent_id,
    createdAt: row.created_at,
  };
}

function favoriteFolderName(value: unknown): string {
  const name = typeof value === "string" ? value.trim() : "";
  if (!name || name.length > 100 || /[\\/\u0000-\u001f\u007f]/.test(name)) {
    throw new ApiError(400, "invalid_folder_name", "收藏夹名称必须为 1-100 个字符，且不能包含斜杠");
  }
  return name;
}

function getFavoriteFolder(db: DatabaseSync, id: string): FavoriteFolderRow {
  const folder = db
    .prepare(
      `SELECT id, name, parent_id, created_at
       FROM favorite_folders
       WHERE id = ?`,
    )
    .get(id) as FavoriteFolderRow | undefined;
  if (!folder) throw new ApiError(404, "favorite_folder_not_found", "收藏夹不存在");
  return folder;
}

function defaultFavoriteFolderId(db: DatabaseSync): string {
  const existing = db
    .prepare("SELECT id FROM favorite_folders WHERE id = ?")
    .get(DEFAULT_FAVORITE_FOLDER_ID) as { id: string } | undefined;
  if (existing) return existing.id;
  db.prepare(
    `INSERT INTO favorite_folders (id, name, parent_id, created_at)
     VALUES (?, '收藏', NULL, ?)`,
  ).run(DEFAULT_FAVORITE_FOLDER_ID, new Date().toISOString());
  return DEFAULT_FAVORITE_FOLDER_ID;
}

function assertUniqueFolderName(
  db: DatabaseSync,
  name: string,
  parentId: string | null,
  exceptId?: string,
) {
  const duplicate = db
    .prepare(
      `SELECT id
       FROM favorite_folders
       WHERE COALESCE(parent_id, '') = COALESCE(?, '')
         AND name = ? COLLATE NOCASE
         AND id != ?`,
    )
    .get(parentId, name, exceptId ?? "") as { id: string } | undefined;
  if (duplicate) {
    throw new ApiError(409, "favorite_folder_exists", "同级目录中已存在同名收藏夹");
  }
}

function authenticate(db: DatabaseSync, request: FastifyRequest) {
  const session = sessionFromRequest(db, request);
  if (!session) throw new ApiError(401, "unauthorized", "请先登录");
  touchSession(db, session.id);
  return session;
}

function queryInteger(value: unknown, field: string): number | undefined {
  if (value == null || value === "") return undefined;
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed < 0) {
    throw new ApiError(400, "invalid_query", `${field} 参数不合法`);
  }
  return parsed;
}

function sessionMetadata(body: {
  deviceId?: unknown;
  deviceName?: unknown;
  platform?: unknown;
} | null | undefined): SessionMetadata {
  const text = (value: unknown): string | null =>
    typeof value === "string" && value.trim() ? value.trim() : null;
  return {
    deviceId: text(body?.deviceId),
    deviceName: text(body?.deviceName),
    platform: text(body?.platform),
  };
}

function mediaFilePath(config: Config, storedName: string): string {
  if (path.basename(storedName) !== storedName) {
    throw new ApiError(500, "invalid_storage_path", "媒体存储路径异常");
  }
  return path.join(config.dataDir, "media", storedName);
}

async function removeFile(filePath: string, log: FastifyInstance["log"]): Promise<void> {
  try {
    await fs.promises.unlink(filePath);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
      log.warn({ err: error, filePath }, "failed to remove media file");
    }
  }
}

function createWebSocketHub(app: FastifyInstance, db: DatabaseSync) {
  const clients = new Map<WebSocket, string>();

  function broadcast(payload: unknown): void {
    const message = JSON.stringify(payload);
    for (const client of clients.keys()) {
      if (client.readyState === 1) client.send(message);
    }
  }

  const latestSeq = (): number => {
    const row = db.prepare("SELECT COALESCE(MAX(seq), 0) AS seq FROM messages").get() as {
      seq: number;
    };
    return Number(row.seq);
  };

  const heartbeat = setInterval(() => {
    for (const client of clients.keys()) client.ping();
  }, 25_000);
  heartbeat.unref();

  function disconnectSession(sessionId: string): void {
    for (const [client, clientSessionId] of clients) {
      if (clientSessionId !== sessionId) continue;
      if (client.readyState === 1) {
        client.send(JSON.stringify({ type: "session.revoked" }));
      }
      client.close(1008, "session revoked");
    }
  }

  function disconnectAllExcept(keepSessionId: string): void {
    for (const [client, sessionId] of clients) {
      if (sessionId === keepSessionId) {
        client.close(1008, "credentials changed");
      } else {
        if (client.readyState === 1) {
          client.send(JSON.stringify({ type: "session.revoked" }));
        }
        client.close(1008, "credentials changed");
      }
    }
    clients.clear();
  }

  app.addHook("onClose", async () => {
    clearInterval(heartbeat);
    for (const client of clients.keys()) client.close(1001, "server closing");
    clients.clear();
  });

  return {
    clients,
    broadcast,
    disconnectAllExcept,
    disconnectSession,
    isOnline: (sessionId: string) => [...clients.values()].includes(sessionId),
    latestSeq,
  };
}

export async function buildServer(options: BuildOptions = {}): Promise<FastifyInstance> {
  const config = loadConfig(options.config);
  const db = openDatabase(config.dataDir);
  const app = Fastify({
    logger: options.logger ? { level: process.env.LOG_LEVEL ?? "info" } : false,
    trustProxy: config.trustProxy,
    bodyLimit: 1024 * 1024,
  });

  await app.register(cookie);
  await app.register(helmet, { contentSecurityPolicy: false });
  await app.register(rateLimit, {
    max: config.rateLimitMax,
    timeWindow: "1 minute",
  });
  await app.register(websocket);
  if (config.staticDir) {
    await app.register(staticFiles, {
      root: config.staticDir,
      prefix: "/",
      wildcard: false,
    });
  }
  app.addContentTypeParser(
    "application/octet-stream",
    { bodyLimit: config.maxUploadBytes },
    (_request, payload, done) => done(null, payload),
  );

  const hub = createWebSocketHub(app, db);
  const cleanupStaleTempFiles = async () => {
    try {
      const tempDir = path.join(config.dataDir, "tmp");
      const cutoff = Date.now() - 60 * 60 * 1000;
      for (const entry of await fs.promises.readdir(tempDir, {
        withFileTypes: true,
      })) {
        if (!entry.isFile() || !entry.name.endsWith(".part")) continue;
        const filePath = path.join(tempDir, entry.name);
        const stat = await fs.promises.stat(filePath).catch(() => null);
        if (stat && stat.mtimeMs < cutoff) await removeFile(filePath, app.log);
      }
    } catch (error) {
      app.log.warn({ err: error }, "failed to clean stale temporary files");
    }
  };

  app.addHook("onReady", async () => {
    await cleanupStaleTempFiles();
    const now = new Date().toISOString();
    const stale = db
      .prepare(
        "SELECT id, stored_name FROM uploads WHERE status = 'pending' AND created_at < ?",
      )
      .all(new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString()) as {
      id: string;
      stored_name: string;
    }[];
    for (const upload of stale) {
      db.prepare("DELETE FROM uploads WHERE id = ?").run(upload.id);
      await removeFile(mediaFilePath(config, upload.stored_name), app.log);
    }
    db.prepare("DELETE FROM sessions WHERE expires_at <= ?").run(now);
  });

  const cleanupTimer = setInterval(async () => {
    await cleanupStaleTempFiles();
    const stale = db
      .prepare(
        "SELECT id, stored_name FROM uploads WHERE status = 'pending' AND created_at < ?",
      )
      .all(new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString()) as {
      id: string;
      stored_name: string;
    }[];
    for (const upload of stale) {
      db.prepare("DELETE FROM uploads WHERE id = ?").run(upload.id);
      await removeFile(mediaFilePath(config, upload.stored_name), app.log);
    }
  }, 60 * 60 * 1000);
  cleanupTimer.unref();

  app.addHook("onClose", async () => {
    clearInterval(cleanupTimer);
    db.close();
  });

  app.setErrorHandler((error, _request, reply) => {
    if ((error as { validation?: unknown }).validation) {
      reply.code(400).send({ code: "invalid_request", message: "请求参数不合法" });
      return;
    }
    if (error instanceof ApiError) {
      sendError(reply, error);
      return;
    }
    const statusCode = (error as { statusCode?: number }).statusCode;
    if (statusCode && statusCode >= 400 && statusCode < 500) {
      reply.code(statusCode).send({
        code: "request_rejected",
        message: "请求格式或大小不合法",
      });
      return;
    }
    app.log.error({ err: error }, "unhandled request error");
    sendError(reply, error);
  });

  app.get("/api/v1/health", async () => ({ ok: true }));

  app.post<{
    Body: {
      username?: string;
      password?: string;
      deviceId?: string;
      deviceName?: string;
      platform?: string;
    };
  }>(
    "/api/v1/auth/login",
    { config: { rateLimit: { max: 5 } } },
    async (request, reply) => {
      const username = request.body?.username?.trim() ?? "";
      const password = request.body?.password ?? "";
      if (!(await verifyPassword(db, username, password))) {
        throw new ApiError(401, "invalid_credentials", "账号或密码错误");
      }
      const token = createSession(
        db,
        config.webSessionDays,
        sessionMetadata(request.body),
      );
      const cookieValue = sessionCookie(
        token,
        config.webSessionDays,
        config.cookieSecure,
      );
      reply.setCookie(cookieValue.name, cookieValue.value, cookieValue.options);
      return { username };
    },
  );

  app.post<{
    Body: {
      username?: string;
      password?: string;
      deviceId?: string;
      deviceName?: string;
      platform?: string;
    };
  }>(
    "/api/v1/auth/device-login",
    { config: { rateLimit: { max: 5 } } },
    async (request, reply) => {
      if (request.headers.origin) {
        throw new ApiError(403, "browser_forbidden", "浏览器请使用网页登录接口");
      }
      const username = request.body?.username?.trim() ?? "";
      const password = request.body?.password ?? "";
      if (!(await verifyPassword(db, username, password))) {
        throw new ApiError(401, "invalid_credentials", "账号或密码错误");
      }
      return {
        token: createSession(
          db,
          config.sessionDays,
          sessionMetadata(request.body),
        ),
        username,
        expiresIn: config.sessionDays * 86_400,
      };
    },
  );

  app.get<{
    Querystring: {
      deviceId?: string;
      deviceName?: string;
      platform?: string;
    };
  }>("/api/v1/auth/session", async (request, reply) => {
    const currentSession = authenticate(db, request);
    updateSessionMetadata(db, currentSession.id, sessionMetadata(request.query));
    const account = db.prepare("SELECT username FROM account WHERE id = 1").get() as {
      username: string;
    };
    const cookieToken = request.cookies.ym_session;
    if (cookieToken && !request.headers.authorization) {
      const session = sessionFromToken(db, cookieToken);
      if (session) {
        extendSession(db, session.id, config.webSessionDays);
        const refreshed = sessionCookie(
          cookieToken,
          config.webSessionDays,
          config.cookieSecure,
        );
        reply.setCookie(refreshed.name, refreshed.value, refreshed.options);
      }
    }
    return { username: account.username };
  });

  app.get("/api/v1/auth/sessions", async (request) => {
    const currentSession = authenticate(db, request);
    const rows = db
      .prepare(
        `SELECT id, device_name AS deviceName, platform,
                created_at AS createdAt, expires_at AS expiresAt,
                last_seen_at AS lastSeenAt
         FROM sessions
         WHERE expires_at > ?
         ORDER BY CASE WHEN id = ? THEN 0 ELSE 1 END,
                  COALESCE(last_seen_at, created_at) DESC`,
      )
      .all(new Date().toISOString(), currentSession.id) as {
      id: string;
      deviceName: string | null;
      platform: string | null;
      createdAt: string;
      expiresAt: string;
      lastSeenAt: string | null;
    }[];
    return {
      items: rows.map((row) => ({
        ...row,
        current: row.id === currentSession.id,
        online: hub.isOnline(row.id),
      })),
    };
  });

  app.delete<{ Params: { sessionId: string } }>(
    "/api/v1/auth/sessions/:sessionId",
    async (request, reply) => {
      const currentSession = authenticate(db, request);
      const sessionId = assertUuid(request.params.sessionId, "sessionId");
      const target = db
        .prepare("SELECT id FROM sessions WHERE id = ?")
        .get(sessionId) as { id: string } | undefined;
      if (!target) throw new ApiError(404, "session_not_found", "登录会话不存在");
      revokeSession(db, sessionId);
      hub.disconnectSession(sessionId);
      if (sessionId === currentSession.id) {
        const expiredCookie = clearSessionCookie(config.cookieSecure);
        reply.clearCookie(expiredCookie.name, expiredCookie.options);
      }
      return reply.code(204).send();
    },
  );

  app.put<{
    Body: {
      username?: string;
      currentPassword?: string;
      newPassword?: string;
    };
  }>("/api/v1/auth/account", async (request, reply) => {
    const currentSession = authenticate(db, request);
    const account = db.prepare("SELECT username FROM account WHERE id = 1").get() as {
      username: string;
    };
    const currentPassword = request.body?.currentPassword ?? "";
    if (!(await verifyPassword(db, account.username, currentPassword))) {
      throw new ApiError(401, "invalid_credentials", "当前密码错误");
    }
    const newUsername = request.body?.username?.trim() ?? "";
    if (newUsername.length < 1 || newUsername.length > 100) {
      throw new ApiError(400, "invalid_username", "用户名必须为 1-100 个字符");
    }
    const newPassword = request.body?.newPassword ?? "";
    if (newPassword !== "" && (newPassword.length < 8 || newPassword.length > 200)) {
      throw new ApiError(400, "invalid_password", "新密码必须为 8-200 个字符");
    }

    await setAccount(db, newUsername, newPassword || currentPassword);
    const webSession = Boolean(request.headers.origin);
    const sessionDays = webSession ? config.webSessionDays : config.sessionDays;
    const token = createSession(db, sessionDays, {
      deviceId: currentSession.deviceId,
      deviceName: currentSession.deviceName,
      platform: currentSession.platform,
    });
    const cookieValue = sessionCookie(
      token,
      sessionDays,
      config.cookieSecure,
    );
    reply.setCookie(cookieValue.name, cookieValue.value, cookieValue.options);
    hub.disconnectAllExcept(currentSession.id);
    return webSession ? { username: newUsername } : { username: newUsername, token };
  });

  app.post("/api/v1/auth/logout", async (request, reply) => {
    const session = sessionFromRequest(db, request);
    if (session) revokeSession(db, session.id);
    const expiredCookie = clearSessionCookie(config.cookieSecure);
    reply.clearCookie(expiredCookie.name, expiredCookie.options);
    return reply.code(204).send();
  });

  app.put<{ Params: { uploadId: string } }>(
    "/api/v1/uploads/:uploadId",
    async (request, reply) => {
      authenticate(db, request);
      const uploadId = assertUuid(request.params.uploadId, "uploadId");
      const existing = db
        .prepare(`SELECT ${UPLOAD_COLUMNS} FROM uploads WHERE id = ?`)
        .get(uploadId) as UploadRecord | undefined;
      if (existing) {
        const body = request.body as Readable | undefined;
        body?.resume?.();
        return reply.code(200).send({
          id: existing.id,
          name: existing.originalName,
          mime: existing.mime,
          size: Number(existing.size),
        });
      }

      const declaredLength = Number(request.headers["content-length"] ?? 0);
      if (declaredLength > config.maxUploadBytes) {
        (request.body as Readable).resume();
        throw new ApiError(413, "file_too_large", "单个附件不能超过 50 MB");
      }
      const usage = db
        .prepare("SELECT COALESCE(SUM(size), 0) AS size FROM uploads")
        .get() as { size: number };
      if (Number(usage.size) + Math.max(declaredLength, 0) > config.maxStorageBytes) {
        (request.body as Readable).resume();
        throw new ApiError(507, "storage_full", "服务器存储空间不足");
      }

      const body = request.body as Readable | null;
      if (!body || typeof body[Symbol.asyncIterator] !== "function") {
        throw new ApiError(400, "empty_file", "附件内容为空");
      }

      const tempPath = path.join(config.dataDir, "tmp", `${uploadId}-${randomUUID()}.part`);
      const handle = await fs.promises.open(tempPath, "wx");
      const hash = createHash("sha256");
      let size = 0;
      let moved = false;
      try {
        try {
          for await (const chunk of body) {
            const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
            size += bytes.length;
            if (size > config.maxUploadBytes) {
              throw new ApiError(413, "file_too_large", "单个附件不能超过 50 MB");
            }
            if (Number(usage.size) + size > config.maxStorageBytes) {
              throw new ApiError(507, "storage_full", "服务器存储空间不足");
            }
            hash.update(bytes);
            await handle.write(bytes);
          }
        } finally {
          await handle.close();
        }
        if (size === 0) {
          throw new ApiError(400, "empty_file", "附件内容为空");
        }

        const originalName = decodeFileName(
          typeof request.headers["x-file-name"] === "string"
            ? request.headers["x-file-name"]
            : undefined,
        );
        const detected = await fileTypeFromFile(tempPath);
        const fallbackExtension = path
          .extname(originalName)
          .slice(1)
          .toLowerCase()
          .replace(/[^a-z0-9]/g, "")
          .slice(0, 10);
        const extension = detected?.ext ?? (fallbackExtension || "bin");
        const mime =
          detected?.mime === "image/svg+xml"
            ? "application/octet-stream"
            : detected?.mime ?? "application/octet-stream";
        const storedName = `${uploadId}.${extension}`;
        const finalPath = mediaFilePath(config, storedName);
        await fs.promises.rename(tempPath, finalPath);
        moved = true;
        const createdAt = new Date().toISOString();
        try {
          db.prepare(
            `INSERT INTO uploads
             (id, original_name, mime, size, stored_name, sha256, status, created_at)
             VALUES (?, ?, ?, ?, ?, ?, 'pending', ?)`,
          ).run(
            uploadId,
            originalName,
            mime,
            size,
            storedName,
            hash.digest("hex"),
            createdAt,
          );
        } catch (error) {
          await fs.promises.unlink(finalPath).catch(() => undefined);
          const duplicate = db
            .prepare(`SELECT ${UPLOAD_COLUMNS} FROM uploads WHERE id = ?`)
            .get(uploadId) as UploadRecord | undefined;
          if (duplicate) {
            return {
              id: duplicate.id,
              name: duplicate.originalName,
              mime: duplicate.mime,
              size: Number(duplicate.size),
            };
          }
          throw error;
        }
        return reply.code(201).send({
          id: uploadId,
          name: originalName,
          mime,
          size,
        });
      } finally {
        if (!moved) await removeFile(tempPath, app.log);
      }
    },
  );

  app.post<{
    Body: { id?: string; text?: string; attachmentIds?: unknown };
  }>("/api/v1/messages", async (request, reply) => {
    authenticate(db, request);
    const id = assertUuid(request.body?.id, "id");
    const text = typeof request.body?.text === "string" ? request.body.text : "";
    const attachmentIds = request.body?.attachmentIds ?? [];
    if (!Array.isArray(attachmentIds) || attachmentIds.length > 4) {
      throw new ApiError(400, "invalid_attachments", "每条消息最多包含 4 个附件");
    }
    if (text.length > 10_000) {
      throw new ApiError(400, "text_too_long", "文字不能超过 10000 个字符");
    }
    if (!text.trim() && attachmentIds.length === 0) {
      throw new ApiError(400, "empty_message", "消息不能为空");
    }
    const ids = attachmentIds.map((value, index) =>
      assertUuid(value, `attachmentIds[${index}]`),
    );
    if (new Set(ids).size !== ids.length) {
      throw new ApiError(400, "duplicate_attachment", "附件 ID 不能重复");
    }

    const existing = getMessageById(db, id);
    if (existing) {
      const sameContent =
        existing.text === text &&
        existing.attachments.length === ids.length &&
        existing.attachments.every(
          (attachment, index) => attachment.id === ids[index],
        );
      if (!sameContent) {
        throw new ApiError(
          409,
          "idempotency_conflict",
          "消息 ID 已存在，但请求内容不一致",
        );
      }
      return reply.code(200).send(existing);
    }

    const uploads = ids.map((attachmentId) => {
      const upload = db
        .prepare(`SELECT ${UPLOAD_COLUMNS} FROM uploads WHERE id = ?`)
        .get(attachmentId) as UploadRecord | undefined;
      if (!upload || upload.status !== "pending") {
        throw new ApiError(409, "attachment_unavailable", "附件不存在或已被使用");
      }
      return upload;
    });
    const totalSize = uploads.reduce((sum, upload) => sum + Number(upload.size), 0);
    if (totalSize > config.maxMessageBytes) {
      throw new ApiError(413, "message_too_large", "单条消息附件总大小超过限制");
    }

    const createdAt = new Date().toISOString();
    let seq = 0;
    db.exec("BEGIN IMMEDIATE");
    try {
      const result = db
        .prepare("INSERT INTO messages (id, text, created_at) VALUES (?, ?, ?)")
        .run(id, text, createdAt);
      seq = Number(result.lastInsertRowid);
      const insertAttachment = db.prepare(
        "INSERT INTO message_attachments (message_seq, attachment_id, position) VALUES (?, ?, ?)",
      );
      const markAttached = db.prepare(
        "UPDATE uploads SET status = 'attached', attached_at = ? WHERE id = ?",
      );
      ids.forEach((attachmentId, index) => {
        insertAttachment.run(seq, attachmentId, index + 1);
        markAttached.run(createdAt, attachmentId);
      });
      db.exec("COMMIT");
    } catch (error) {
      db.exec("ROLLBACK");
      const duplicate = getMessageById(db, id);
      if (duplicate) return reply.code(200).send(duplicate);
      throw error;
    }

    const message = getMessageBySeq(db, seq);
    hub.broadcast({ type: "message.created", message });
    return reply.code(201).send(message);
  });

  app.get<{
    Querystring: {
      limit?: string;
      before?: string;
      after?: string;
      q?: unknown;
    };
  }>("/api/v1/messages", async (request) => {
    authenticate(db, request);
    const limitValue = queryInteger(request.query.limit, "limit") ?? 30;
    if (limitValue < 1 || limitValue > 100) {
      throw new ApiError(400, "invalid_query", "limit 必须在 1 到 100 之间");
    }
    const before = queryInteger(request.query.before, "before");
    const after = queryInteger(request.query.after, "after");
    if (before != null && after != null) {
      throw new ApiError(400, "invalid_query", "before 和 after 不能同时使用");
    }
    if (request.query.q != null) {
      if (typeof request.query.q !== "string") {
        throw new ApiError(400, "invalid_query", "搜索内容格式不合法");
      }
      const query = request.query.q.trim();
      if (!query) {
        throw new ApiError(400, "invalid_query", "搜索内容不能为空");
      }
      if (query.length > 100) {
        throw new ApiError(400, "invalid_query", "搜索内容不能超过 100 个字符");
      }
      if (after != null) {
        throw new ApiError(400, "invalid_query", "搜索不支持 after 参数");
      }
      return searchMessages(db, query, limitValue, before);
    }
    return listMessages(db, limitValue, before, after);
  });

  app.delete("/api/v1/messages", async (request, reply) => {
    authenticate(db, request);
    let filesToRemove: { stored_name: string }[] = [];
    db.exec("BEGIN IMMEDIATE");
    try {
      filesToRemove = db
        .prepare(
          `SELECT u.stored_name
           FROM uploads u
           WHERE u.status = 'pending'
              OR NOT EXISTS (
                SELECT 1
                FROM message_attachments ma
                JOIN message_favorites f ON f.message_seq = ma.message_seq
                WHERE ma.attachment_id = u.id
              )`,
        )
        .all() as { stored_name: string }[];
      db.prepare(
        `DELETE FROM messages
         WHERE seq NOT IN (SELECT message_seq FROM message_favorites)`,
      ).run();
      db.prepare(
        `DELETE FROM uploads
         WHERE status = 'pending'
            OR id NOT IN (SELECT attachment_id FROM message_attachments)`,
      ).run();
      db.exec("COMMIT");
    } catch (error) {
      db.exec("ROLLBACK");
      throw error;
    }

    const mediaDir = path.join(config.dataDir, "media");
    for (const file of filesToRemove) {
      await removeFile(path.join(mediaDir, file.stored_name), app.log);
    }
    const tempDir = path.join(config.dataDir, "tmp");
    for (const entry of await fs.promises.readdir(tempDir, { withFileTypes: true })) {
      if (entry.isFile()) await removeFile(path.join(tempDir, entry.name), app.log);
    }
    hub.broadcast({ type: "messages.cleared" });
    return reply.code(204).send();
  });

  app.get("/api/v1/favorites", async (request) => {
    authenticate(db, request);
    return listFavorites(db);
  });

  app.post<{
    Body: { name?: unknown; parentId?: unknown };
  }>("/api/v1/favorite-folders", async (request, reply) => {
    authenticate(db, request);
    const name = favoriteFolderName(request.body?.name);
    let parentId: string | null = null;
    if (request.body?.parentId != null && request.body.parentId !== "") {
      parentId = assertUuid(request.body.parentId, "parentId");
      getFavoriteFolder(db, parentId);
    }
    assertUniqueFolderName(db, name, parentId);
    const folder: FavoriteFolderRow = {
      id: randomUUID(),
      name,
      parent_id: parentId,
      created_at: new Date().toISOString(),
    };
    db.prepare(
      `INSERT INTO favorite_folders (id, name, parent_id, created_at)
       VALUES (?, ?, ?, ?)`,
    ).run(folder.id, folder.name, folder.parent_id, folder.created_at);
    hub.broadcast({ type: "favorites.changed" });
    return reply.code(201).send(favoriteFolderFromRow(folder));
  });

  app.put<{
    Params: { folderId: string };
    Body: { name?: unknown };
  }>("/api/v1/favorite-folders/:folderId", async (request) => {
    authenticate(db, request);
    const folderId = assertUuid(request.params.folderId, "folderId");
    const folder = getFavoriteFolder(db, folderId);
    const name = favoriteFolderName(request.body?.name);
    assertUniqueFolderName(db, name, folder.parent_id, folder.id);
    db.prepare("UPDATE favorite_folders SET name = ? WHERE id = ?").run(
      name,
      folder.id,
    );
    hub.broadcast({ type: "favorites.changed" });
    return { ...favoriteFolderFromRow(folder), name };
  });

  app.delete<{ Params: { folderId: string } }>(
    "/api/v1/favorite-folders/:folderId",
    async (request, reply) => {
      authenticate(db, request);
      const folderId = assertUuid(request.params.folderId, "folderId");
      getFavoriteFolder(db, folderId);
      db.prepare("DELETE FROM favorite_folders WHERE id = ?").run(folderId);
      hub.broadcast({ type: "favorites.changed" });
      return reply.code(204).send();
    },
  );

  app.put<{
    Params: { id: string };
    Body: { folderId?: unknown };
  }>("/api/v1/messages/:id/favorite", async (request) => {
    authenticate(db, request);
    const messageId = assertUuid(request.params.id, "id");
    const message = db
      .prepare("SELECT seq FROM messages WHERE id = ?")
      .get(messageId) as { seq: number } | undefined;
    if (!message) throw new ApiError(404, "message_not_found", "消息不存在");
    const existingFavorite = db
      .prepare("SELECT folder_id FROM message_favorites WHERE message_seq = ?")
      .get(Number(message.seq)) as { folder_id: string } | undefined;
    const requestedFolderId = request.body?.folderId;
    let folderId: string;
    if (requestedFolderId == null || requestedFolderId === "") {
      folderId = existingFavorite?.folder_id ?? defaultFavoriteFolderId(db);
    } else {
      folderId = assertUuid(requestedFolderId, "folderId");
      getFavoriteFolder(db, folderId);
    }
    db.prepare(
      `INSERT INTO message_favorites (message_seq, folder_id, created_at)
       VALUES (?, ?, ?)
       ON CONFLICT(message_seq) DO UPDATE SET
         folder_id = excluded.folder_id,
         created_at = excluded.created_at`,
    ).run(Number(message.seq), folderId, new Date().toISOString());
    hub.broadcast({ type: "favorites.changed" });
    return { messageId, folderId };
  });

  app.delete<{ Params: { id: string } }>(
    "/api/v1/messages/:id/favorite",
    async (request, reply) => {
      authenticate(db, request);
      const messageId = assertUuid(request.params.id, "id");
      const message = db
        .prepare("SELECT seq FROM messages WHERE id = ?")
        .get(messageId) as { seq: number } | undefined;
      if (!message) throw new ApiError(404, "message_not_found", "消息不存在");
      db.prepare("DELETE FROM message_favorites WHERE message_seq = ?").run(
        Number(message.seq),
      );
      hub.broadcast({ type: "favorites.changed" });
      return reply.code(204).send();
    },
  );

  app.delete<{ Params: { id: string } }>(
    "/api/v1/messages/:id",
    async (request, reply) => {
      authenticate(db, request);
      const id = assertUuid(request.params.id, "id");
      const row = db
        .prepare("SELECT seq FROM messages WHERE id = ?")
        .get(id) as { seq: number } | undefined;
      if (!row) throw new ApiError(404, "message_not_found", "消息不存在");
      const uploads = db
        .prepare(
          `SELECT u.id, u.stored_name
           FROM message_attachments ma
           JOIN uploads u ON u.id = ma.attachment_id
           WHERE ma.message_seq = ?`,
        )
        .all(row.seq) as { id: string; stored_name: string }[];

      db.exec("BEGIN IMMEDIATE");
      try {
        db.prepare("DELETE FROM messages WHERE seq = ?").run(row.seq);
        const deleteUpload = db.prepare("DELETE FROM uploads WHERE id = ?");
        for (const upload of uploads) deleteUpload.run(upload.id);
        db.exec("COMMIT");
      } catch (error) {
        db.exec("ROLLBACK");
        throw error;
      }
      for (const upload of uploads) {
        await removeFile(mediaFilePath(config, upload.stored_name), app.log);
      }
      hub.broadcast({ type: "message.deleted", id, seq: Number(row.seq) });
      return reply.code(204).send();
    },
  );

  app.get<{ Params: { attachmentId: string }; Querystring: { download?: string } }>(
    "/api/v1/files/:attachmentId",
    async (request, reply) => {
      authenticate(db, request);
      const attachmentId = assertUuid(request.params.attachmentId, "attachmentId");
      const upload = db
        .prepare(
          `SELECT u.id, u.original_name AS originalName, u.mime, u.size,
                  u.stored_name AS storedName, u.sha256, u.status,
                  u.created_at AS createdAt
           FROM uploads u
           JOIN message_attachments ma ON ma.attachment_id = u.id
           WHERE u.id = ? AND u.status = 'attached'`,
        )
        .get(attachmentId) as UploadRecord | undefined;
      if (!upload) throw new ApiError(404, "attachment_not_found", "附件不存在");
      const filePath = mediaFilePath(config, upload.storedName);
      const stat = await fs.promises.stat(filePath).catch(() => null);
      if (!stat) throw new ApiError(404, "attachment_file_missing", "附件文件不存在");

      const forceDownload = request.query.download === "1";
      const canDisplayInline =
        !forceDownload &&
        upload.mime.startsWith("image/") &&
        upload.mime !== "image/svg+xml";
      const disposition = canDisplayInline ? "inline" : "attachment";
      const encodedName = encodeURIComponent(upload.originalName);
      reply.header(
        "Content-Disposition",
        `${disposition}; filename*=UTF-8''${encodedName}`,
      );
      reply.header("Content-Type", upload.mime);
      reply.header("Accept-Ranges", "bytes");
      reply.header("Cache-Control", "private, max-age=31536000, immutable");

      const range = request.headers.range;
      if (!range) {
        reply.header("Content-Length", stat.size);
        return reply.send(fs.createReadStream(filePath));
      }
      const match = /^bytes=(\d*)-(\d*)$/.exec(range);
      if (!match) {
        reply.header("Content-Range", `bytes */${stat.size}`);
        return reply.code(416).send();
      }
      const startValue = match[1];
      const endValue = match[2];
      let start: number;
      let end: number;
      if (!startValue && !endValue) {
        reply.header("Content-Range", `bytes */${stat.size}`);
        return reply.code(416).send();
      } else if (!startValue) {
        const suffixLength = Number(endValue);
        if (!Number.isSafeInteger(suffixLength) || suffixLength <= 0) {
          reply.header("Content-Range", `bytes */${stat.size}`);
          return reply.code(416).send();
        }
        start = Math.max(stat.size - suffixLength, 0);
        end = stat.size - 1;
      } else {
        start = Number(startValue);
        end = endValue
          ? Math.min(Number(endValue), stat.size - 1)
          : stat.size - 1;
        if (
          !Number.isSafeInteger(start) ||
          (endValue && !Number.isSafeInteger(end)) ||
          start >= stat.size ||
          end < start
        ) {
          reply.header("Content-Range", `bytes */${stat.size}`);
          return reply.code(416).send();
        }
      }
      reply.code(206);
      reply.header("Content-Range", `bytes ${start}-${end}/${stat.size}`);
      reply.header("Content-Length", end - start + 1);
      return reply.send(fs.createReadStream(filePath, { start, end }));
    },
  );

  await app.register(async (scope) => {
    scope.get("/ws", { websocket: true }, (socket, request) => {
      const origin = request.headers.origin;
      if (origin) {
        try {
          const requestOrigin = `${request.protocol}://${request.host}`;
          if (
            new URL(origin).origin !== new URL(config.publicOrigin).origin &&
            new URL(origin).origin !== new URL(requestOrigin).origin
          ) {
            socket.close(1008, "forbidden origin");
            return;
          }
        } catch {
          socket.close(1008, "invalid origin");
          return;
        }
      }
      const session = sessionFromRequest(db, request);
      if (!session) {
        socket.close(1008, "unauthorized");
        return;
      }
      touchSession(db, session.id);
      hub.clients.set(socket, session.id);
      socket.send(JSON.stringify({ type: "ready", latestSeq: hub.latestSeq() }));
      socket.on("close", () => hub.clients.delete(socket));
      socket.on("error", () => hub.clients.delete(socket));
      socket.on("message", (raw) => {
        if (raw.toString() === "ping") socket.send(JSON.stringify({ type: "pong" }));
      });
    });
  });

  return app;
}

async function start(): Promise<void> {
  const config = loadConfig();
  const app = await buildServer({ config, logger: true });
  await app.listen({ host: config.host, port: config.port });
}

const isMain = process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href;
if (isMain) {
  start().catch((error) => {
    console.error(error);
    process.exit(1);
  });
}

