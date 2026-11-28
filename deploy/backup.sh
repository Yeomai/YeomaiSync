#!/usr/bin/env bash
set -euo pipefail

DATA_DIR="${DATA_DIR:-/www/wwwroot/YeomaiSync/data}"
BACKUP_DIR="${BACKUP_DIR:-/www/backup/yeomai-sync}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"

if [[ ! -f "$DATA_DIR/app.db" ]]; then
  echo "SQLite database not found: $DATA_DIR/app.db" >&2
  exit 1
fi

mkdir -p "$BACKUP_DIR"
stamp="$(date +%Y%m%d-%H%M%S)"
archive="$BACKUP_DIR/yeomai-sync-$stamp.tar.gz"

# Run this while the BaoTa Node project is stopped so SQLite and media share
# one consistent point in time. Restart the project after the script finishes.
tar -C "$(dirname "$DATA_DIR")" -czf "$archive" "$(basename "$DATA_DIR")"
find "$BACKUP_DIR" -type f -name 'yeomai-sync-*.tar.gz' -mtime "+$RETENTION_DAYS" -delete
echo "Backup written to $archive"

