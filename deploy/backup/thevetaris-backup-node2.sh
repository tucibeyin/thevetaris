#!/usr/bin/env bash
# ==============================================================================
# thevetaris Offsite Encrypted Backup (Tier 2 - nodeT -> node2 RAID-1 via SFTP)
# Location: /usr/local/sbin/thevetaris-backup-node2.sh
# Technology: Restic over restricted SFTP-only SSH key (AES-256 + Poly1305)
# Scope: PostgreSQL (vetaris SQL) + .env + deploy/secrets.env + public/ + nginx/systemd
# Credentials: Loaded strictly from /var/www/thevetaris.com/deploy/secrets.env
# ==============================================================================
set -euo pipefail

SECRETS_FILE="${VETARIS_SECRETS_FILE:-/var/www/thevetaris.com/deploy/secrets.env}"
APP_DIR="/var/www/thevetaris.com"
STAGING_DIR="/var/backups/thevetaris/staging-node2"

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

: "${VETARIS_RESTIC_OFFSITE_PASSWORD:?VETARIS_RESTIC_OFFSITE_PASSWORD is required in deploy/secrets.env}"
: "${VETARIS_BACKUP_OFFSITE_REPO:?VETARIS_BACKUP_OFFSITE_REPO is required in deploy/secrets.env}"

SSH_HOST="${VETARIS_BACKUP_SSH_HOST:-135.125.223.43}"
SSH_USER="${VETARIS_BACKUP_SSH_USER:-tucibeyin}"
SSH_PORT="${VETARIS_BACKUP_SSH_PORT:-2222}"
SSH_KEY="${VETARIS_BACKUP_SSH_KEY:-/home/tucibeyin/.ssh/id_ed25519_backup}"

if [[ ! -f "$SSH_KEY" ]]; then
    echo "ERROR: Offsite backup SSH key not found: $SSH_KEY" >&2
    exit 1
fi

PG_HOST="${PG_BACKUP_HOST:-${DB_HOST:-127.0.0.1}}"
PG_PORT="${PG_BACKUP_PORT:-${DB_PORT:-5432}}"
PG_DB="${PG_BACKUP_DB:-${DB_NAME:-vetaris}}"
PG_USER="${PG_BACKUP_USER:-${DB_USER:-tucibeyin}}"
PG_PASS="${PG_BACKUP_PASSWORD:-${DB_PASS:-}}"

if [[ -z "$PG_PASS" ]]; then
    echo "ERROR: PG_BACKUP_PASSWORD (or DB_PASS) is required in $SECRETS_FILE!" >&2
    exit 1
fi

mkdir -p /root/.ssh
chmod 700 /root/.ssh

export RESTIC_REPOSITORY="$VETARIS_BACKUP_OFFSITE_REPO"
export RESTIC_PASSWORD="$VETARIS_RESTIC_OFFSITE_PASSWORD"
SFTP_OPT="sftp.command=ssh -i ${SSH_KEY} -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts -p ${SSH_PORT} ${SSH_USER}@${SSH_HOST} -s sftp"

# 1. Initialize offsite Restic repository on node2 if needed
if ! restic -o "$SFTP_OPT" snapshots >/dev/null 2>&1; then
    echo "[$(date -Iseconds)] Initializing thevetaris offsite Restic repository on node2..."
    restic -o "$SFTP_OPT" init
fi

# 2. Prepare clean staging directory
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

# 3. Push encrypted snapshot to node2 RAID-1
echo "[$(date -Iseconds)] Backing up thevetaris to node2 ($VETARIS_BACKUP_OFFSITE_REPO)..."
BACKUP_PATHS=("$STAGING_DIR")
if [[ -d "$APP_DIR/public" ]]; then
    BACKUP_PATHS+=("$APP_DIR/public")
fi

restic -o "$SFTP_OPT" backup "${BACKUP_PATHS[@]}" \
    --tag automated \
    --tag thevetaris \
    --tag node2_offsite \
    --host nodeT

# 4. Enforce offsite retention policy on node2 RAID-1
restic -o "$SFTP_OPT" forget \
    --tag thevetaris \
    --keep-daily 14 \
    --keep-weekly 8 \
    --keep-monthly 12 \
    --prune

echo "[$(date -Iseconds)] thevetaris offsite backup to node2 completed!"
restic -o "$SFTP_OPT" snapshots --latest 3
