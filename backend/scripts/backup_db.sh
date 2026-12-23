#!/usr/bin/env bash
set -euo pipefail

# Timestamped backup for MongoDB, SQLite settings store, and local ChromaDB directory.
# Usage: MONGO_URI="mongodb://localhost:27017" ./backend/scripts/backup_db.sh [backup_root]

BACKUP_ROOT="${1:-./backups}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DEST="${BACKUP_ROOT}/${STAMP}"
MONGO_URI="${MONGO_URI:-mongodb://localhost:27017}"
DB_NAME="${DB_NAME:-ai_code_assistant}"

mkdir -p "${DEST}"

if command -v mongodump >/dev/null 2>&1; then
  mongodump --uri="${MONGO_URI}" --db="${DB_NAME}" --out="${DEST}/mongo"
else
  echo "WARN: mongodump not found; skipping MongoDB dump." >&2
fi

if [ -f "backend/data/genie_settings.db" ]; then
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "backend/data/genie_settings.db" ".backup '${DEST}/genie_settings.db'"
  else
    cp "backend/data/genie_settings.db" "${DEST}/genie_settings.db"
  fi
fi

if [ -d "backend/data/artifacts/chroma_db" ]; then
  cp -r "backend/data/artifacts/chroma_db" "${DEST}/chroma_db"
fi

echo "Backup completed: ${DEST}"
