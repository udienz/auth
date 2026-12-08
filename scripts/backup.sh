#!/usr/bin/env bash
# Daily PostgreSQL dump of the authentik database, run by deploy/auth-backup.timer.
# Keeps the last 14 dumps in backups/. Copy them off the host too (README, "Backups").
set -euo pipefail

dir="${AUTH_DIR:-/srv/auth}"
keep=14

cd "$dir"
mkdir -p backups
out="backups/daily-$(date -u +%Y%m%dT%H%M%SZ).sql.gz"
# shellcheck disable=SC2016  # variables are expanded inside the container
docker compose exec -T postgresql sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' </dev/null | gzip > "$out.part"
gzip -t "$out.part"
mv "$out.part" "$out"
# shellcheck disable=SC2012
ls -1t backups/daily-*.sql.gz | tail -n +$((keep + 1)) | xargs -r rm --
echo "Wrote $out"
