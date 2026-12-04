import fs from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

export function openDatabase(dataDir: string): DatabaseSync {
  fs.mkdirSync(path.join(dataDir, "media"), { recursive: true });
  fs.mkdirSync(path.join(dataDir, "tmp"), { recursive: true });
  const db = new DatabaseSync(path.join(dataDir, "app.db"));
  const version = db.prepare("PRAGMA user_version").get() as { user_version: number };
  if (Number(version.user_version) > 5) {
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
      kind TEXT NOT NULL DEFAULT 'shared',
      created_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS message_attachments (
      message_seq INTEGER NOT NULL REFERENCES messages(seq) ON DELETE CASCADE,
      attachment_id TEXT NOT NULL UNIQUE REFERENCES uploads(id),
      position INTEGER NOT NULL,
      PRIMARY KEY (message_seq, position)
    );

    CREATE TABLE IF NOT EXISTS favorite_folders (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      parent_id TEXT REFERENCES favorite_folders(id) ON DELETE CASCADE,
      created_at TEXT NOT NULL
    );
    CREATE UNIQUE INDEX IF NOT EXISTS favorite_folders_parent_name_idx
      ON favorite_folders(COALESCE(parent_id, ''), name COLLATE NOCASE);

    CREATE TABLE IF NOT EXISTS message_favorites (
      message_seq INTEGER PRIMARY KEY REFERENCES messages(seq) ON DELETE CASCADE,
      folder_id TEXT NOT NULL REFERENCES favorite_folders(id) ON DELETE CASCADE,
      created_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS message_favorites_folder_idx
      ON message_favorites(folder_id);

    CREATE TABLE IF NOT EXISTS devices (
      id TEXT PRIMARY KEY,
      public_key TEXT NOT NULL,
      key_generation INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS direct_transfers (
      id TEXT PRIMARY KEY,
      message_seq INTEGER NOT NULL UNIQUE REFERENCES messages(seq) ON DELETE CASCADE,
      sender_device_id TEXT NOT NULL,
      sender_name TEXT NOT NULL,
      sender_platform TEXT NOT NULL,
      recipient_device_id TEXT NOT NULL,
      recipient_name TEXT NOT NULL,
      recipient_platform TEXT NOT NULL,
      text TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL CHECK (
        status IN (
          'waiting', 'transferring', 'verifying', 'completed',
          'rejected', 'canceled', 'failed', 'expired'
        )
      ),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      completed_at TEXT,
      error_code TEXT,
      error_message TEXT
    );

    CREATE TABLE IF NOT EXISTS direct_transfer_files (
      transfer_id TEXT NOT NULL REFERENCES direct_transfers(id) ON DELETE CASCADE,
      file_id TEXT NOT NULL,
      position INTEGER NOT NULL,
      name TEXT NOT NULL,
      mime TEXT NOT NULL,
      size INTEGER NOT NULL,
      sha256 TEXT NOT NULL,
      PRIMARY KEY (transfer_id, position)
    );
    CREATE INDEX IF NOT EXISTS direct_transfer_files_name_idx
      ON direct_transfer_files(name COLLATE NOCASE);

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
  const messageColumns = new Set(
    (db.prepare("PRAGMA table_info(messages)").all() as { name: string }[]).map(
      (column) => column.name,
    ),
  );
  if (!messageColumns.has("kind")) {
    db.exec("ALTER TABLE messages ADD COLUMN kind TEXT NOT NULL DEFAULT 'shared'");
  }
  const directTransferColumns = new Set(
    (
      db.prepare("PRAGMA table_info(direct_transfers)").all() as {
        name: string;
      }[]
    ).map((column) => column.name),
  );
  if (!directTransferColumns.has("text")) {
    db.exec(
      "ALTER TABLE direct_transfers ADD COLUMN text TEXT NOT NULL DEFAULT ''",
    );
  }
  db.exec("CREATE INDEX IF NOT EXISTS sessions_activity_idx ON sessions(last_seen_at)");
  db.exec("PRAGMA user_version = 5");
  return db;
}

