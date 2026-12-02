#!/usr/bin/env bash
# ==============================================================================
# thevetaris Local Encrypted Backup (Tier 1 - Hot Vault on nodeD)
# Location: /usr/local/sbin/thevetaris-backup-local.sh
# Technology: Restic (Content-Defined Chunking - CDC / AES-256 + Poly1305)
# Scope: PostgreSQL (vetaris SQL) + .env + deploy/secrets.env + public/ + nginx/systemd
# Credentials: Loaded strictly from /var/www/thevetaris.com/deploy/secrets.env
# ==============================================================================
set -euo pipefail

SECRETS_FILE="${VETARIS_SECRETS_FILE:-/var/www/thevetaris.com/deploy/secrets.env}"
APP_DIR="/var/www/thevetaris.com"
STAGING_DIR="/var/backups/thevetaris/staging-local"

cleanup() {
    rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

if [[ ! -f "$SECRETS_FILE" ]]; then
    echo "ERROR: $SECRETS_FILE not found!" >&2
    exit 1
fi

set -a
# shellcheck source=/dev/null
source "$SECRETS_FILE"
set +a

: "${VETARIS_RESTIC_LOCAL_PASSWORD:?VETARIS_RESTIC_LOCAL_PASSWORD is required in deploy/secrets.env}"
LOCAL_REPO="${VETARIS_BACKUP_LOCAL_REPO:-/var/backups/thevetaris/restic}"

PG_HOST="${PG_BACKUP_HOST:-${DB_HOST:-127.0.0.1}}"
PG_PORT="${PG_BACKUP_PORT:-${DB_PORT:-5432}}"
PG_DB="${PG_BACKUP_DB:-${DB_NAME:-vetaris}}"
PG_USER="${PG_BACKUP_USER:-${DB_USER:-tucibeyin}}"
PG_PASS="${PG_BACKUP_PASSWORD:-${DB_PASS:-}}"

if [[ -z "$PG_PASS" ]]; then
    echo "ERROR: PG_BACKUP_PASSWORD (or DB_PASS) is required in $SECRETS_FILE!" >&2
    exit 1
fi

mkdir -p "$LOCAL_REPO"
chmod 700 /var/backups/thevetaris "$LOCAL_REPO"

export RESTIC_REPOSITORY="$LOCAL_REPO"
export RESTIC_PASSWORD="$VETARIS_RESTIC_LOCAL_PASSWORD"

# 1. Initialize local Restic repository if needed
if ! restic snapshots >/dev/null 2>&1; then
    echo "[$(date -Iseconds)] Initializing local Restic repository ($LOCAL_REPO)..."
    restic init
fi

# 2. Prepare clean staging directory (fixed path for CDC parent matching)
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR/config" "$STAGING_DIR/system"
chmod 700 "$STAGING_DIR"

PGPASSWORD="$PG_PASS" pg_dump -U "$PG_USER" -h "$PG_HOST" -p "$PG_PORT" -Fp "$PG_DB" > "$STAGING_DIR/vetaris.sql"
chmod 600 "$STAGING_DIR/vetaris.sql"

if [[ -f "$APP_DIR/.env" ]]; then
    cp -p "$APP_DIR/.env" "$STAGING_DIR/config/.env"
    chmod 600 "$STAGING_DIR/config/.env"
fi
cp -p "$SECRETS_FILE" "$STAGING_DIR/config/secrets.env"
chmod 600 "$STAGING_DIR/config/secrets.env"

if [[ -d /etc/nginx/sites-available ]]; then
    cp -a /etc/nginx/sites-available "$STAGING_DIR/system/nginx-sites-available"
fi
if [[ -f /etc/systemd/system/vetaris.service ]]; then
    cp -p /etc/systemd/system/vetaris.service "$STAGING_DIR/system/vetaris.service"
fi

# 3. Create encrypted Restic snapshot (staging + media directory directly)
echo "[$(date -Iseconds)] Backing up thevetaris to local Restic repository..."
BACKUP_PATHS=("$STAGING_DIR")
if [[ -d "$APP_DIR/public" ]]; then
    BACKUP_PATHS+=("$APP_DIR/public")
fi

restic backup "${BACKUP_PATHS[@]}" \
    --tag automated \
    --tag thevetaris \
    --tag local_vault \
    --host nodeD

# 4. Enforce local retention policy
restic forget \
    --tag thevetaris \
    --keep-daily 7 \
    --keep-weekly 4 \
    --keep-monthly 3 \
    --prune

echo "[$(date -Iseconds)] Local Restic backup completed successfully."
restic snapshots --latest 3
