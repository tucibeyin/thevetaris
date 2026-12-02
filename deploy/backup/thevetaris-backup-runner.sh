#!/usr/bin/env bash
# ==============================================================================
# thevetaris Unified Automated Backup Runner (Tier 1 Local + Tier 2 node2 Offsite)
# Location: /usr/local/sbin/thevetaris-backup-runner.sh
# Scope:
#   1. Tier 1 Local Restic Vault on nodeT (/var/backups/thevetaris/restic)
#   2. Tier 2 Offsite node2 RAID-1 Restic Vault (sftp -> /project/2g/backups/thevetaris-restic)
# ==============================================================================
set -uo pipefail

EXIT_CODE=0

echo "[$(date -Iseconds)] === Tier 1: Local Restic Backup (nodeT) ==="
if ! /usr/local/sbin/thevetaris-backup-local.sh; then
    echo "[$(date -Iseconds)] ERROR: Local Restic backup failed!" >&2
    EXIT_CODE=1
fi

echo "[$(date -Iseconds)] === Tier 2: Offsite Restic Backup (node2 RAID-1) ==="
if ! /usr/local/sbin/thevetaris-backup-node2.sh; then
    echo "[$(date -Iseconds)] ERROR: Offsite node2 Restic backup failed!" >&2
    EXIT_CODE=1
fi

if [[ $EXIT_CODE -eq 0 ]]; then
    echo "[$(date -Iseconds)] thevetaris local + node2 offsite backup cycle completed successfully!"
else
    echo "[$(date -Iseconds)] thevetaris backup cycle completed with errors (exit=$EXIT_CODE)." >&2
fi

exit "$EXIT_CODE"
