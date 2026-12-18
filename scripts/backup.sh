#!/usr/bin/env bash
# On the server: a dump of the database into /var/backups/open-erp, 14 days kept. Every night
# (cron, from server-setup.sh), and before every deploy (deploy.sh), named "pre-deploy".
#   scripts/backup.sh               the nightly one, <day>.dump
#   scripts/backup.sh pre-deploy    <day>-<time>-pre-deploy.dump
# To restore one (it replaces what's in the database):
#   docker compose -f docker-compose.prod.yml exec -T db \
#       pg_restore -U open_erp -d open_erp --clean --if-exists < /var/backups/open-erp/<file>.dump
#
# Two optional lines in the server's .env, and a real firm's data needs both:
#   BACKUP_REMOTE=b2-crypt:open-erp     an rclone remote (`rclone config`, as root) each dump is
#                                       copied to, 60 days kept there. A dump on this server alone
#                                       dies with its disk; make the remote an rclone "crypt" one,
#                                       the dumps hold every customer and payment
#   BACKUP_PING_URL=https://hc-ping.com/<uuid>   pinged when a backup is done and at <url>/fail
#                                       when it fails (healthchecks.io and the like), which tell
#                                       someone when a night passes without one
set -euo pipefail
cd "$(dirname "$0")/.."
out=/var/backups/open-erp
if [ "${1:-}" = pre-deploy ]; then
    file=$out/$(date +%F-%H%M)-pre-deploy.dump
else
    file=$out/$(date +%F).dump
fi
setting() { sed -n "s/^$1=//p" .env 2>/dev/null | tail -1; }
remote=$(setting BACKUP_REMOTE)
ping=$(setting BACKUP_PING_URL)

failed() {
    rm -f "$file.part"
    echo "$(date -Is) backup FAILED" >&2
    [ -n "$ping" ] && curl -fsS -m 10 --retry 3 "$ping/fail" > /dev/null || true
}
trap failed ERR

# to a .part first: a dump that fails halfway never looks like a good one
docker compose -f docker-compose.prod.yml exec -T db pg_dump -U open_erp -Fc open_erp > "$file.part"
# a dump that pg_restore can't read is no backup: its table of contents must load
docker compose -f docker-compose.prod.yml exec -T db pg_restore --list < "$file.part" > /dev/null
mv "$file.part" "$file"
find "$out" -name '*.dump' -mtime +14 -delete

if [ -n "$remote" ]; then
    rclone copy "$file" "$remote/"
    rclone delete --min-age 60d --include '*.dump' "$remote/"
fi
[ -n "$ping" ] && curl -fsS -m 10 --retry 3 "$ping" > /dev/null || true
echo "$(date -Is) $file $(du -h "$file" | cut -f1)${remote:+, copied to $remote}"
