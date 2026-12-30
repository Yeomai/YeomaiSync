import { AudioRelay } from "./audio.js";
import fs from "node:fs";
import { createServer, connect, type Socket } from "node:net";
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
  DirectTransfer,
  DirectTransferFile,
  DirectTransferStatus,
  Message,
  RegisteredDevice,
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
  kind: "shared" | "lan_transfer";
  created_at: string;
};

type DirectTransferRow = {
  id: string;
  message_seq: number;
  sender_device_id: string;
  sender_name: string;
  sender_platform: string;
  recipient_device_id: string;
  recipient_name: string;
  recipient_platform: string;
  text: string;
  status: DirectTransferStatus;
  created_at: string;
  updated_at: string;
  completed_at: string | null;
  error_code: string | null;
  error_message: string | null;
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

export type TcpProxy = {
  port: number;
  close: () => Promise<void>;
};

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DEFAULT_FAVORITE_FOLDER_ID = "00000000-0000-4000-8000-000000000001";
const UPLOAD_COLUMNS =
  "id, original_name AS originalName, mime, size, stored_name AS storedName, sha256, status, created_at AS createdAt";
const DIRECT_TRANSFER_STATUSES = new Set<DirectTransferStatus>([
  "waiting",
  "transferring",
  "verifying",
  "completed",
  "rejected",
  "canceled",
  "failed",
  "expired",
]);
const TERMINAL_DIRECT_STATUSES = new Set<DirectTransferStatus>([
  "completed",
  "rejected",
  "canceled",
  "failed",
  "expired",
]);
const DIRECT_TRANSITIONS: Record<
  DirectTransferStatus,
  ReadonlySet<DirectTransferStatus>
> = {
  waiting: new Set(["transferring", "rejected", "canceled", "failed", "expired"]),
  transferring: new Set(["verifying", "canceled", "failed", "expired"]),
  verifying: new Set(["completed", "failed", "expired"]),
  completed: new Set(),
  rejected: new Set(),
  canceled: new Set(),
  failed: new Set(),
  expired: new Set(),
};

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

function directFileName(value: unknown, position: number): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new ApiError(400, "invalid_file", `files[${position}].name 不能为空`);
  }
  const name = path
    .basename(value.trim())
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .slice(0, 255);
  if (!name) throw new ApiError(400, "invalid_file", `files[${position}].name 不合法`);
  return name;
}

function directTransferStatus(value: unknown): DirectTransferStatus {
  if (
    typeof value !== "string" ||
    !DIRECT_TRANSFER_STATUSES.has(value as DirectTransferStatus)
  ) {
    throw new ApiError(400, "invalid_status", "直传状态不合法");
  }
  return value as DirectTransferStatus;
}

function formatBytes(value: number): string {
  if (value < 1024) return `${value} B`;
  if (value < 1024 * 1024) return `${(value / 1024).toFixed(1)} KB`;
  return `${(value / (1024 * 1024)).toFixed(1)} MB`;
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
  const message: Message = {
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
    kind: row.kind,
    createdAt: row.created_at,
  };
  if (row.kind === "lan_transfer") {
    message.directTransfer = directTransferFromSeq(db, Number(row.seq));
  }
  return message;
}

function directTransferFromSeq(
  db: DatabaseSync,
  seq: number,
): DirectTransfer | undefined {
  const row = db
    .prepare(
      `SELECT id, message_seq, sender_device_id, sender_name, sender_platform,
              recipient_device_id, recipient_name, recipient_platform, text, status,
              created_at, updated_at, completed_at, error_code, error_message
       FROM direct_transfers
       WHERE message_seq = ?`,
    )
    .get(seq) as DirectTransferRow | undefined;
  if (!row) return undefined;
  const files = db
    .prepare(
      `SELECT file_id, name, mime, size, sha256
       FROM direct_transfer_files
       WHERE transfer_id = ?
       ORDER BY position ASC`,
    )
    .all(row.id) as {
    file_id: string;
    name: string;
    mime: string;
    size: number;
    sha256: string;
  }[];
  return {
    transferId: row.id,
    status: row.status,
    sender: {
      id: row.sender_device_id,
      name: row.sender_name,
      platform: row.sender_platform,
    },
    recipient: {
      id: row.recipient_device_id,
      name: row.recipient_name,
      platform: row.recipient_platform,
    },
    text: row.text,
    files: files.map(
      (file): DirectTransferFile => ({
        id: file.file_id,
        name: file.name,
        mime: file.mime,
        size: Number(file.size),
        sha256: file.sha256,
      }),
    ),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    completedAt: row.completed_at,
    errorCode: row.error_code,
    errorMessage: row.error_message,
  };
}

function getMessageById(db: DatabaseSync, id: string): Message | null {
  const row = db
    .prepare("SELECT id, seq, text, kind, created_at FROM messages WHERE id = ?")
    .get(id) as MessageRow | undefined;
  return row ? messageFromRow(db, row) : null;
}

function getMessageBySeq(db: DatabaseSync, seq: number): Message {
  const row = db
    .prepare("SELECT id, seq, text, kind, created_at FROM messages WHERE seq = ?")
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
        "SELECT id, seq, text, kind, created_at FROM messages WHERE seq < ? ORDER BY seq DESC LIMIT ?",
      )
      .all(before, limit + 1) as MessageRow[];
    const hasMore = rows.length > limit;
    rows = rows.slice(0, limit).reverse();
    return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
  }
  if (after != null) {
    rows = db
      .prepare(
        "SELECT id, seq, text, kind, created_at FROM messages WHERE seq > ? ORDER BY seq ASC LIMIT ?",
      )
      .all(after, limit + 1) as MessageRow[];
    const hasMore = rows.length > limit;
    rows = rows.slice(0, limit);
    return { items: rows.map((row) => messageFromRow(db, row)), hasMore };
  }
  rows = db
    .prepare("SELECT id, seq, text, kind, created_at FROM messages ORDER BY seq DESC LIMIT ?")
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
    SELECT m.id, m.seq, m.text, m.kind, m.created_at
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
      OR EXISTS (
        SELECT 1
        FROM direct_transfers dt
        JOIN direct_transfer_files dtf ON dtf.transfer_id = dt.id
        WHERE dt.message_seq = m.seq
          AND instr(lower(dtf.name), lower(?)) > 0
      )
    )`;
  const parameters: (string | number)[] = [query, query, query];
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
      `SELECT m.id, m.seq, m.text, m.kind, m.created_at,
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

function currentDeviceId(db: DatabaseSync, sessionId: string): string | null {
  const row = db
    .prepare("SELECT device_id AS deviceId FROM sessions WHERE id = ?")
    .get(sessionId) as { deviceId: string | null } | undefined;
  return row?.deviceId ?? null;
}

function listRegisteredDevices(
  db: DatabaseSync,
  sessionId: string,
  isSessionOnline: (id: string) => boolean,
): RegisteredDevice[] {
  const ownDeviceId = currentDeviceId(db, sessionId);
  const rows = db
    .prepare(
      `SELECT s.id AS session_id, s.device_id AS device_id,
              s.device_name AS device_name, s.platform,
              s.last_seen_at AS last_seen_at, s.created_at AS created_at,
              d.public_key, d.key_generation
       FROM sessions s
       LEFT JOIN devices d ON d.id = s.device_id
       WHERE s.expires_at > ? AND s.device_id IS NOT NULL
       ORDER BY COALESCE(s.last_seen_at, s.created_at) DESC`,
    )
    .all(new Date().toISOString()) as {
    session_id: string;
    device_id: string;
    device_name: string | null;
    platform: string | null;
    last_seen_at: string | null;
    created_at: string;
    public_key: string | null;
    key_generation: number | null;
  }[];
  const byDevice = new Map<string, RegisteredDevice>();
  for (const row of rows) {
    const existing = byDevice.get(row.device_id);
    if (existing) {
      existing.online ||= isSessionOnline(row.session_id);
      if (row.last_seen_at && (!existing.lastSeenAt || row.last_seen_at > existing.lastSeenAt)) {
        existing.lastSeenAt = row.last_seen_at;
      }
      continue;
    }
    byDevice.set(row.device_id, {
      id: row.device_id,
      name: row.device_name,
      platform: row.platform,
      online: isSessionOnline(row.session_id),
      current: row.device_id === ownDeviceId,
      lastSeenAt: row.last_seen_at,
      publicKey: row.public_key,
      keyGeneration: row.key_generation == null ? null : Number(row.key_generation),
    });
  }
  return [...byDevice.values()].sort((left, right) => {
    if (left.current !== right.current) return left.current ? -1 : 1;
    if (left.online !== right.online) return left.online ? -1 : 1;
    return (right.lastSeenAt ?? "").localeCompare(left.lastSeenAt ?? "");
  });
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
  const audio = new AudioRelay();
  const clients = new Map<WebSocket, string>();
  const alive = new Map<WebSocket, boolean>();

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
    for (const client of clients.keys()) {
      if (!alive.get(client)) {
        client.terminate();
        continue;
      }
      alive.set(client, false);
      client.ping();
    }
  }, 25_000);
  heartbeat.unref();

  function sendDevicesSnapshot(client: WebSocket, sessionId: string): void {
    if (client.readyState !== 1) return;
    client.send(
      JSON.stringify({
        type: "devices.snapshot",
        items: listRegisteredDevices(db, sessionId, (id) =>
          [...clients.values()].includes(id),
        ),
      }),
    );
  }

  function broadcastDevicesChanged(): void {
    for (const [client, sessionId] of clients) {
      if (client.readyState !== 1) continue;
      client.send(
        JSON.stringify({
          type: "devices.changed",
          items: listRegisteredDevices(db, sessionId, (id) =>
            [...clients.values()].includes(id),
          ),
        }),
      );
    }
  }

  function disconnectSession(sessionId: string): void {
    audio.disconnect(id => id !== sessionId);
    for (const [client, clientSessionId] of clients) {
      if (clientSessionId !== sessionId) continue;
      if (client.readyState === 1) {
        client.send(JSON.stringify({ type: "session.revoked" }));
      }
      client.close(1008, "session revoked");
    }
  }

  function disconnectAllExcept(keepSessionId: string): void {
    audio.disconnect(() => false);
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
    audio.disconnect(() => false);
    clearInterval(heartbeat);
    for (const client of clients.keys()) client.close(1001, "server closing");
    clients.clear();
    alive.clear();
  });

  return {
    clients,
    audio,
    alive,
    broadcast,
    broadcastDevicesChanged,
    disconnectAllExcept,
    disconnectSession,
    isOnline: (sessionId: string) => [...clients.values()].includes(sessionId),
    sendDevicesSnapshot,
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
    rewriteUrl: (request) => {
      const url = request.url ?? "/";
      const queryIndex = url.indexOf("?");
      const pathname = queryIndex === -1 ? url : url.slice(0, queryIndex);
      if (
        pathname !== config.gatewayPrefix &&
        !pathname.startsWith(`${config.gatewayPrefix}/`)
      ) {
        return url;
      }
      const suffix = queryIndex === -1 ? "" : url.slice(queryIndex);
      return (pathname.slice(config.gatewayPrefix.length) || "/") + suffix;
    },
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
      wildcard: true,
    });
    app.get("/", (_request, reply) => reply.sendFile("index.html"));
  }
  app.addContentTypeParser(
    "application/octet-stream",
    { bodyLimit: config.maxUploadBytes },
    (_request, payload, done) => done(null, payload),
  );

  const hub = createWebSocketHub(app, db);
  const expireStaleDirectTransfers = (): void => {
    const cutoff = new Date(Date.now() - 30 * 60 * 1000).toISOString();
    const stale = db
      .prepare(
        `SELECT id FROM direct_transfers
         WHERE status IN ('waiting', 'transferring', 'verifying')
           AND updated_at < ?`,
      )
      .all(cutoff) as { id: string }[];
    const update = db.prepare(
      `UPDATE direct_transfers
       SET status = 'expired', updated_at = ?, error_code = 'transfer_timeout',
           error_message = '直传超过 30 分钟没有更新'
       WHERE id = ?`,
    );
    for (const transfer of stale) {
      update.run(new Date().toISOString(), transfer.id);
      const message = getMessageById(db, transfer.id);
      if (message) hub.broadcast({ type: "message.updated", message });
    }
  };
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
    expireStaleDirectTransfers();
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
  const directTransferTimer = setInterval(expireStaleDirectTransfers, 60_000);
  directTransferTimer.unref();

  app.addHook("onClose", async () => {
    clearInterval(cleanupTimer);
    clearInterval(directTransferTimer);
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

  app.put<{
    Body: {
      deviceId?: unknown;
      name?: unknown;
      platform?: unknown;
      publicKey?: unknown;
      keyGeneration?: unknown;
    };
  }>("/api/v1/devices/self", async (request) => {
    const currentSession = authenticate(db, request);
    const deviceId = assertUuid(request.body?.deviceId, "deviceId");
    if (!currentSession.deviceId || currentSession.deviceId !== deviceId) {
      throw new ApiError(403, "device_mismatch", "设备与会话不一致");
    }
    const publicKey = request.body?.publicKey;
    if (
      typeof publicKey !== "string" ||
      !/^[A-Za-z0-9_-]{43}$/.test(publicKey) ||
      Buffer.from(publicKey, "base64url").length !== 32
    ) {
      throw new ApiError(400, "invalid_public_key", "设备公钥格式不合法");
    }
    const keyGeneration = Number(request.body?.keyGeneration);
    if (!Number.isSafeInteger(keyGeneration) || keyGeneration < 1) {
      throw new ApiError(400, "invalid_key_generation", "设备公钥代次不合法");
    }
    const name =
      typeof request.body?.name === "string" && request.body.name.trim()
        ? request.body.name.trim().slice(0, 200)
        : currentSession.deviceName;
    const platform =
      typeof request.body?.platform === "string" && request.body.platform.trim()
        ? request.body.platform.trim().slice(0, 50)
        : currentSession.platform;
    updateSessionMetadata(db, currentSession.id, {
      deviceName: name,
      platform,
    });
    const existing = db
      .prepare(
        "SELECT public_key AS publicKey, key_generation AS keyGeneration FROM devices WHERE id = ?",
      )
      .get(deviceId) as
      | { publicKey: string; keyGeneration: number }
      | undefined;
    if (existing && Number(existing.keyGeneration) > keyGeneration) {
      throw new ApiError(409, "stale_key_generation", "设备公钥代次已更新");
    }
    const now = new Date().toISOString();
    db.prepare(
      `INSERT INTO devices
       (id, public_key, key_generation, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         public_key = excluded.public_key,
         key_generation = excluded.key_generation,
         updated_at = excluded.updated_at`,
    ).run(deviceId, publicKey, keyGeneration, now, now);
    hub.broadcastDevicesChanged();
    return {
      id: deviceId,
      name,
      platform,
      publicKey,
      keyGeneration,
    };
  });

  app.get("/api/v1/devices", async (request) => {
    const currentSession = authenticate(db, request);
    return {
      items: listRegisteredDevices(db, currentSession.id, hub.isOnline),
    };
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
    if (session) {
      revokeSession(db, session.id);
      hub.audio.disconnect(id => id !== session.id);
    }
    const expiredCookie = clearSessionCookie(config.cookieSecure);
    reply.clearCookie(expiredCookie.name, expiredCookie.options);
    return reply.code(204).send();
  });

  app.post<{
    Body: {
      transferId?: unknown;
      recipientDeviceId?: unknown;
      status?: unknown;
      text?: unknown;
      files?: unknown;
    };
  }>("/api/v1/direct-transfers", async (request, reply) => {
    const currentSession = authenticate(db, request);
    if (!currentSession.deviceId) {
      throw new ApiError(409, "device_not_registered", "当前设备尚未完成设备登记");
    }
    const senderDevice = db
      .prepare("SELECT id FROM devices WHERE id = ?")
      .get(currentSession.deviceId) as { id: string } | undefined;
    if (!senderDevice) {
      throw new ApiError(409, "device_not_registered", "当前设备尚未完成公钥登记");
    }
    const transferId = assertUuid(request.body?.transferId, "transferId");
    const recipientDeviceId = assertUuid(
      request.body?.recipientDeviceId,
      "recipientDeviceId",
    );
    if (recipientDeviceId === currentSession.deviceId) {
      throw new ApiError(400, "same_device", "不能向当前设备发送局域网文件");
    }
    const recipient = db
      .prepare("SELECT id FROM devices WHERE id = ?")
      .get(recipientDeviceId) as { id: string } | undefined;
    if (!recipient) {
      throw new ApiError(404, "device_not_found", "接收设备不存在");
    }
    const status = directTransferStatus(request.body?.status ?? "waiting");
    if (status !== "waiting") {
      throw new ApiError(400, "invalid_initial_status", "直传记录必须以等待状态创建");
    }
    const text =
      typeof request.body?.text === "string" ? request.body.text : "";
    if (text.length > 10_000) {
      throw new ApiError(400, "text_too_long", "文字不能超过 10000 个字符");
    }
    const rawFiles = request.body?.files;
    if (!Array.isArray(rawFiles) || rawFiles.length > 4) {
      throw new ApiError(400, "invalid_files", "每次直传最多包含 4 个文件");
    }
    const files: DirectTransferFile[] = rawFiles.map((value, position) => {
      if (!value || typeof value !== "object") {
        throw new ApiError(400, "invalid_file", `files[${position}] 不合法`);
      }
      const file = value as Record<string, unknown>;
      const id = assertUuid(file.id, `files[${position}].id`);
      const name = directFileName(file.name, position);
      const mime =
        typeof file.mime === "string" && file.mime.trim()
          ? file.mime.trim().slice(0, 255)
          : "application/octet-stream";
      const size = Number(file.size);
      if (
        !Number.isSafeInteger(size) ||
        size <= 0 ||
        size > config.maxUploadBytes
      ) {
        throw new ApiError(413, "direct_file_too_large", "单个直传文件大小不合法");
      }
      const sha256 = typeof file.sha256 === "string" ? file.sha256.toLowerCase() : "";
      if (!/^[0-9a-f]{64}$/.test(sha256)) {
        throw new ApiError(400, "invalid_sha256", "文件 SHA-256 格式不合法");
      }
      return { id, name, mime, size, sha256 };
    });
    if (new Set(files.map((file) => file.id)).size !== files.length) {
      throw new ApiError(400, "duplicate_file", "直传文件 ID 不能重复");
    }
    if (!text.trim() && files.length === 0) {
      throw new ApiError(400, "empty_message", "消息不能为空");
    }
    if (files.reduce((sum, file) => sum + file.size, 0) > config.maxMessageBytes) {
      throw new ApiError(413, "direct_message_too_large", "单次直传文件总大小超过限制");
    }

    const existing = getMessageById(db, transferId);
    if (existing) {
      const transfer = existing.directTransfer;
      const same =
        transfer?.recipient.id === recipientDeviceId &&
        (transfer.text ?? "") === text &&
        transfer.files.length === files.length &&
        transfer.files.every(
          (file, index) =>
            file.id === files[index].id &&
            file.name === files[index].name &&
            file.size === files[index].size &&
            file.sha256 === files[index].sha256,
        );
      if (!same) {
        throw new ApiError(
          409,
          "direct_transfer_conflict",
          "直传 ID 已存在，但请求内容不一致",
        );
      }
      return reply.code(200).send(existing);
    }

    const senderName = currentSession.deviceName ?? "未知设备";
    const senderPlatform = currentSession.platform ?? "unknown";
    const recipientSession = db
      .prepare(
        `SELECT device_name AS deviceName, platform
         FROM sessions
         WHERE device_id = ? AND expires_at > ?
         ORDER BY COALESCE(last_seen_at, created_at) DESC LIMIT 1`,
      )
      .get(recipientDeviceId, new Date().toISOString()) as
      | { deviceName: string | null; platform: string | null }
      | undefined;
    const recipientName = recipientSession?.deviceName ?? "未知设备";
    const recipientPlatform = recipientSession?.platform ?? "unknown";
    const totalSize = files.reduce((sum, file) => sum + file.size, 0);
    const createdAt = new Date().toISOString();
    const summary =
      `局域网直传：${senderName} → ${recipientName}`
      + `（${files.length} 个文件，${formatBytes(totalSize)}）`;
    let seq = 0;
    db.exec("BEGIN IMMEDIATE");
    try {
      const result = db
        .prepare(
          "INSERT INTO messages (id, text, kind, created_at) VALUES (?, ?, 'lan_transfer', ?)",
        )
        .run(transferId, summary, createdAt);
      seq = Number(result.lastInsertRowid);
      db.prepare(
        `INSERT INTO direct_transfers
         (id, message_seq, sender_device_id, sender_name, sender_platform,
          recipient_device_id, recipient_name, recipient_platform, text, status,
          created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      ).run(
        transferId,
        seq,
        currentSession.deviceId,
        senderName,
        senderPlatform,
        recipientDeviceId,
        recipientName,
        recipientPlatform,
        text,
        status,
        createdAt,
        createdAt,
      );
      const insertFile = db.prepare(
        `INSERT INTO direct_transfer_files
         (transfer_id, file_id, position, name, mime, size, sha256)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      );
      files.forEach((file, index) => {
        insertFile.run(
          transferId,
          file.id,
          index + 1,
          file.name,
          file.mime,
          file.size,
          file.sha256,
        );
      });
      db.exec("COMMIT");
    } catch (error) {
      db.exec("ROLLBACK");
      const duplicate = getMessageById(db, transferId);
      if (duplicate) return reply.code(200).send(duplicate);
      throw error;
    }
    const message = getMessageBySeq(db, seq);
    hub.broadcast({ type: "message.created", message });
    return reply.code(201).send(message);
  });

  app.patch<{
    Params: { transferId: string };
    Body: { status?: unknown; errorCode?: unknown; errorMessage?: unknown };
  }>("/api/v1/direct-transfers/:transferId", async (request) => {
    const currentSession = authenticate(db, request);
    if (!currentSession.deviceId) {
      throw new ApiError(403, "device_mismatch", "当前设备未绑定会话");
    }
    const transferId = assertUuid(request.params.transferId, "transferId");
    const row = db
      .prepare(
        `SELECT id, sender_device_id, status, created_at
         FROM direct_transfers WHERE id = ?`,
      )
      .get(transferId) as
      | {
          id: string;
          sender_device_id: string;
          status: DirectTransferStatus;
          created_at: string;
        }
      | undefined;
    if (!row) throw new ApiError(404, "direct_transfer_not_found", "直传记录不存在");
    if (row.sender_device_id !== currentSession.deviceId) {
      throw new ApiError(403, "direct_transfer_forbidden", "只能更新本机发起的直传");
    }
    const nextStatus = directTransferStatus(request.body?.status);
    if (row.status === nextStatus) return getMessageById(db, transferId);
    if (
      TERMINAL_DIRECT_STATUSES.has(row.status) ||
      !DIRECT_TRANSITIONS[row.status].has(nextStatus)
    ) {
      throw new ApiError(409, "invalid_transition", "直传状态转换不合法");
    }
    const errorCode =
      typeof request.body?.errorCode === "string"
        ? request.body.errorCode.trim().slice(0, 100) || null
        : null;
    const errorMessage =
      typeof request.body?.errorMessage === "string"
        ? request.body.errorMessage.trim().slice(0, 500) || null
        : null;
    const updatedAt = new Date().toISOString();
    db.prepare(
      `UPDATE direct_transfers
       SET status = ?, updated_at = ?, completed_at = ?,
           error_code = ?, error_message = ?
       WHERE id = ?`,
    ).run(
      nextStatus,
      updatedAt,
      nextStatus === "completed" ? updatedAt : null,
      errorCode,
      errorMessage,
      transferId,
    );
    const message = getMessageById(db, transferId);
    if (!message) throw new ApiError(404, "message_not_found", "直传消息不存在");
    hub.broadcast({ type: "message.updated", message });
    return message;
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
    Body: { folderId?: unknown; attachmentIds?: unknown };
  }>("/api/v1/messages/:id/favorite", async (request) => {
    authenticate(db, request);
    const messageId = assertUuid(request.params.id, "id");
    const message = db
      .prepare("SELECT seq, kind FROM messages WHERE id = ?")
      .get(messageId) as { seq: number; kind: "shared" | "lan_transfer" } | undefined;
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
    const archiveRequested = request.body?.attachmentIds !== undefined;
    let conversion:
      | {
          uploads: UploadRecord[];
          files: DirectTransferFile[];
          text: string;
        }
      | undefined;
    if (message.kind === "lan_transfer" && archiveRequested) {
      const rawAttachmentIds = request.body?.attachmentIds;
      if (!Array.isArray(rawAttachmentIds) || rawAttachmentIds.length > 4) {
        throw new ApiError(400, "invalid_attachments", "每条消息最多包含 4 个附件");
      }
      const attachmentIds = rawAttachmentIds.map((value, index) =>
        assertUuid(value, `attachmentIds[${index}]`),
      );
      if (new Set(attachmentIds).size !== attachmentIds.length) {
        throw new ApiError(400, "duplicate_attachment", "附件 ID 不能重复");
      }
      const transfer = directTransferFromSeq(db, Number(message.seq));
      if (!transfer) throw new ApiError(404, "direct_transfer_not_found", "直传记录不存在");
      if (transfer.status !== "completed") {
        throw new ApiError(409, "direct_transfer_incomplete", "直传尚未完成，不能转为服务器收藏");
      }
      if (
        transfer.files.length !== attachmentIds.length ||
        transfer.files.some((file, index) => file.id !== attachmentIds[index])
      ) {
        throw new ApiError(409, "direct_files_mismatch", "上传文件与直传记录不一致");
      }
      const uploads = transfer.files.map((file) => {
        const upload = db
          .prepare(`SELECT ${UPLOAD_COLUMNS} FROM uploads WHERE id = ?`)
          .get(file.id) as UploadRecord | undefined;
        if (
          !upload ||
          upload.status !== "pending" ||
          upload.originalName !== file.name ||
          Number(upload.size) !== file.size ||
          upload.sha256 !== file.sha256
        ) {
          throw new ApiError(
            409,
            "favorite_file_unavailable",
            "收藏文件尚未完整上传或校验失败",
          );
        }
        return upload;
      });
      conversion = { uploads, files: transfer.files, text: transfer.text };
    }

    db.exec("BEGIN IMMEDIATE");
    try {
      if (conversion) {
        const attachedAt = new Date().toISOString();
        const insertAttachment = db.prepare(
          "INSERT INTO message_attachments (message_seq, attachment_id, position) VALUES (?, ?, ?)",
        );
        const markAttached = db.prepare(
          "UPDATE uploads SET status = 'attached', attached_at = ? WHERE id = ?",
        );
        conversion.files.forEach((file, index) => {
          insertAttachment.run(Number(message.seq), file.id, index + 1);
          markAttached.run(attachedAt, file.id);
        });
        db.prepare("UPDATE messages SET text = ?, kind = 'shared' WHERE seq = ?").run(
          conversion.text,
          Number(message.seq),
        );
        db.prepare("DELETE FROM direct_transfers WHERE message_seq = ?").run(
          Number(message.seq),
        );
      }
      db.prepare(
        `INSERT INTO message_favorites (message_seq, folder_id, created_at)
         VALUES (?, ?, ?)
         ON CONFLICT(message_seq) DO UPDATE SET
           folder_id = excluded.folder_id,
           created_at = excluded.created_at`,
      ).run(Number(message.seq), folderId, new Date().toISOString());
      db.exec("COMMIT");
    } catch (error) {
      db.exec("ROLLBACK");
      throw error;
    }
    if (conversion) {
      const converted = getMessageById(db, messageId);
      if (converted) hub.broadcast({ type: "message.updated", message: converted });
    }
    hub.broadcast({ type: "favorites.changed" });
    return {
      messageId,
      folderId,
      message: conversion ? getMessageById(db, messageId) : undefined,
    };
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
      const viaTrimGateway = Boolean(request.headers["x-trim-userid"]);
      if (origin && !viaTrimGateway) {
        try {
          if (
            new URL(origin).origin !== new URL(config.publicOrigin).origin &&
            new URL(origin).host !== request.host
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
      if (request.headers["x-yeomai-audio"] === "1") {
        const target = request.headers["x-yeomai-target"];
        if (Array.isArray(target)) return socket.close(1008);
        hub.audio.attach(socket, session.id, session.deviceId ?? "", session.platform ?? "", target);
        return;
      }
      hub.clients.set(socket, session.id);
      hub.alive.set(socket, true);
      socket.send(JSON.stringify({ type: "ready", audioRelay: 1, latestSeq: hub.latestSeq() }));
      hub.sendDevicesSnapshot(socket, session.id);
      hub.broadcastDevicesChanged();
      socket.on("pong", () => hub.alive.set(socket, true));
      socket.on("close", () => {
        hub.clients.delete(socket);
        hub.alive.delete(socket);
        hub.broadcastDevicesChanged();
      });
      socket.on("error", () => {
        hub.clients.delete(socket);
        hub.alive.delete(socket);
        hub.broadcastDevicesChanged();
      });
      socket.on("message", (raw) => {
        if (raw.toString() === "ping") socket.send(JSON.stringify({ type: "pong" }));
      });
    });
  });

  return app;
}

export async function listenTcpProxy(
  host: string,
  port: number,
  socketPath: string,
): Promise<TcpProxy> {
  const sockets = new Set<Socket>();
  const server = createServer((client) => {
    const upstream = connect(socketPath);
    sockets.add(client);
    sockets.add(upstream);
    client.once("close", () => sockets.delete(client));
    upstream.once("close", () => sockets.delete(upstream));
    client.once("error", () => upstream.destroy());
    upstream.once("error", () => client.destroy());
    client.pipe(upstream).pipe(client);
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => {
      server.off("error", reject);
      resolve();
    });
  });
  const address = server.address();
  if (!address || typeof address === "string") {
    server.close();
    throw new Error("TCP proxy did not expose a port");
  }

  return {
    port: address.port,
    close: async () => {
      for (const socket of sockets) socket.destroy();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    },
  };
}

async function start(): Promise<void> {
  const config = loadConfig();
  const app = await buildServer({ config, logger: true });
  const socketPath = process.env.SOCKET_PATH;
  if (socketPath) {
    await app.listen({ path: socketPath });
  } else {
    await app.listen({ host: config.host, port: config.port });
  }
  const tcpProxy = socketPath
    ? await listenTcpProxy(config.host, config.port, socketPath)
    : undefined;
  const shutdown = (): void => {
    void (async () => {
      await tcpProxy?.close();
      await app.close();
      process.exit(0);
    })();
  };
  process.once("SIGTERM", shutdown);
  process.once("SIGINT", shutdown);
}

const isMain = process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href;
if (isMain) {
  start().catch((error) => {
    console.error(error);
    process.exit(1);
  });
}

