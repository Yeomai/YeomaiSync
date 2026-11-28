import fs from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

export function openDatabase(dataDir: string): DatabaseSync {
  fs.mkdirSync(path.join(dataDir, "media"), { recursive: true });
  fs.mkdirSync(path.join(dataDir, "tmp"), { recursive: true });
  const db = new DatabaseSync(path.join(dataDir, "app.db"));
  const version = db.prepare("PRAGMA user_version").get() as { user_version: number };
  if (Number(version.user_version) > 2) {
    throw new Error("Database schema is newer than this server");
  }
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA foreign_keys = ON;
    PRAGMA busy_timeout = 5000;

    CREATE TABLE IF NOT EXISTS account (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      username TEXT NOT NULL UNIQUE,
      password_hash TEXT NOT NULL,
      password_salt TEXT NOT NULL,
      created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS sessions (
      id TEXT PRIMARY KEY,
      token_hash TEXT NOT NULL UNIQUE,
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      device_id TEXT,
      device_name TEXT,
      platform TEXT,
      last_seen_at TEXT
    );
    CREATE INDEX IF NOT EXISTS sessions_expiry_idx ON sessions(expires_at);

    CREATE TABLE IF NOT EXISTS uploads (
      id TEXT PRIMARY KEY,
      original_name TEXT NOT NULL,
      mime TEXT NOT NULL,
      size INTEGER NOT NULL,
      stored_name TEXT NOT NULL,
      sha256 TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status IN ('pending', 'attached')),
      created_at TEXT NOT NULL,
      attached_at TEXT
    );
    CREATE INDEX IF NOT EXISTS uploads_cleanup_idx ON uploads(status, created_at);

    CREATE TABLE IF NOT EXISTS messages (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      id TEXT NOT NULL UNIQUE,
      text TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS message_attachments (
      message_seq INTEGER NOT NULL REFERENCES messages(seq) ON DELETE CASCADE,
      attachment_id TEXT NOT NULL UNIQUE REFERENCES uploads(id),
      position INTEGER NOT NULL,
      PRIMARY KEY (message_seq, position)
    );

  `);
  const sessionColumns = new Set(
    (db.prepare("PRAGMA table_info(sessions)").all() as { name: string }[]).map(
      (column) => column.name,
    ),
  );
  for (const [name, type] of [
    ["device_id", "TEXT"],
    ["device_name", "TEXT"],
    ["platform", "TEXT"],
    ["last_seen_at", "TEXT"],
  ]) {
    if (!sessionColumns.has(name)) {
      db.exec(`ALTER TABLE sessions ADD COLUMN ${name} ${type}`);
    }
  }
  db.exec("CREATE INDEX IF NOT EXISTS sessions_activity_idx ON sessions(last_seen_at)");
  db.exec("PRAGMA user_version = 2");
  return db;
}

