# Database Backup & Restore Runbook

Backups are created with the existing script:

```bash
MONGO_URI="mongodb+srv://<user>:<pass>@<host>/" DB_NAME="ai_code_assistant" \
  ./backend/scripts/backup_db.sh ./backups
```

Each run writes a UTC-timestamped directory containing:
- `mongo/` — `mongodump` archive of MongoDB collections
- `genie_settings.db` — online SQLite snapshot (if present)
- `chroma_db/` — local ChromaDB vector store copy (if present)

## Restore test (staging or local)

Always test restores into a **separate** database before relying on a backup:

```bash
BACKUP_DIR="./backups/<STAMP>"
RESTORE_DB="ai_code_assistant_restore_test"

# 1. Restore MongoDB into a scratch database
mongorestore --uri="$MONGO_URI" --nsFrom="ai_code_assistant.*" --nsTo="${RESTORE_DB}.*" \
  "${BACKUP_DIR}/mongo/ai_code_assistant"

# 2. Verify document counts match expectations
mongosh "$MONGO_URI" --eval "
  const d = db.getSiblingDB('${RESTORE_DB}');
  printjson({
    users: d.users.countDocuments(),
    chats: d.chats.countDocuments(),
    messages: d.messages.countDocuments(),
    subscriptions: d.subscriptions.countDocuments(),
  });
"

# 3. Verify SQLite integrity (if present)
sqlite3 "${BACKUP_DIR}/genie_settings.db" "PRAGMA integrity_check;"

# 4. Drop scratch database after verification
mongosh "$MONGO_URI" --eval "db.getSiblingDB('${RESTORE_DB}').dropDatabase();"
```

Schedule `backup_db.sh` daily via cron or cloud scheduler and ship `./backups` to encrypted off-host storage (e.g. S3 with lifecycle retention and versioning).
