#!/usr/bin/env bash
# Kossti VPS helper. Run from anywhere: /var/www/kossti-api/kossti.sh <command>
# See Readme/VPS_DEPLOYMENT.md.
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FRONTEND_DIR="${FRONTEND_DIR:-/var/www/kossti}"
FRONTEND_PM2_NAME="${FRONTEND_PM2_NAME:-kossti}"
FRONTEND_URL="${FRONTEND_URL:-http://127.0.0.1:3000}"
API_HEALTH_URL="${API_HEALTH_URL:-http://127.0.0.1:8090/health}"
BACKUP_DIR="${BACKUP_DIR:-/root/backups}"
# While this file exists (deploy or restore running) the watchdog does nothing.
MAINT_LOCK="/tmp/kossti-maintenance.lock"

cd "$APP_DIR"
dc() { docker compose --env-file .env.production -f docker-compose.prod.yml "$@"; }
db_var() { grep -E "^$1=" .env.production | head -1 | cut -d= -f2-; }
# HTTP code of the frontend, or 000 if it does not answer. The site's
# anti-scraper middleware answers 403 to curl, which still means it is up.
frontend_code() { curl -s -m "${1:-5}" -o /dev/null -w "%{http_code}" "$FRONTEND_URL" || true; }
frontend_up() { local c; c="$(frontend_code "${1:-5}")"; [[ "$c" =~ ^[1-4][0-9][0-9]$ ]]; }
# Wait until the api container reports "healthy" (Docker HEALTHCHECK).
wait_api_healthy() {
  local timeout="${1:-150}" waited=0 id status
  while [ "$waited" -lt "$timeout" ]; do
    id="$(dc ps -q api)"
    status="none"
    [ -n "$id" ] && status="$(docker inspect -f '{{.State.Health.Status}}' "$id" 2>/dev/null || echo none)"
    [ "$status" = "healthy" ] && return 0
    sleep 5; waited=$((waited + 5))
  done
  return 1
}
maint_start() { touch "$MAINT_LOCK"; trap 'rm -f "$MAINT_LOCK"' EXIT; }

# Everything runs inside main(), so bash has read the whole script before it
# starts. That matters because "deploy" replaces this file via git.
main() {
case "${1:-help}" in
  start)    dc up -d ;;
  stop)     dc stop ;;
  restart)  dc restart api ;;
  restart-all)
    dc restart
    pm2 restart "$FRONTEND_PM2_NAME" --update-env
    ;;
  deploy)
    # Backend: make the server match GitHub main exactly, back up, rebuild, check.
    maint_start
    echo "== Backend deploy $(date '+%F %T')"
    git fetch origin main
    git checkout -f -B main origin/main
    echo "Commit: $(git log -1 --format='%h %s')"
    "$APP_DIR/kossti.sh" backup
    dc up -d --build api
    docker image prune -f >/dev/null
    echo "Waiting for the API to become healthy..."
    if ! wait_api_healthy 150; then
      echo "ERROR: API is not healthy after deploy. Last log lines:"
      dc logs --tail=80 api
      exit 1
    fi
    curl -fsS -m 5 "$API_HEALTH_URL"; echo
    echo "Backend deploy OK"
    ;;
  deploy-web)
    # Frontend: make the server match GitHub main exactly, build, restart, check.
    maint_start
    echo "== Frontend deploy $(date '+%F %T')"
    cd "$FRONTEND_DIR"
    git fetch origin main
    git checkout -f -B main origin/main
    echo "Commit: $(git log -1 --format='%h %s')"
    npm ci
    npm run build
    pm2 restart "$FRONTEND_PM2_NAME" --update-env
    pm2 save
    sleep 5
    if ! frontend_up 15; then
      echo "ERROR: frontend does not answer after deploy. Last log lines:"
      pm2 logs "$FRONTEND_PM2_NAME" --lines 50 --nostream || true
      exit 1
    fi
    echo "Frontend deploy OK (HTTP $(frontend_code))"
    ;;
  ci)
    # Forced command for the GitHub Actions SSH key (see authorized_keys).
    # Only these words are accepted from GitHub; anything else is refused.
    case "${SSH_ORIGINAL_COMMAND:-}" in
      deploy-api) main deploy ;;
      deploy-web) main deploy-web ;;
      status)     main status ;;
      *) echo "Not allowed: '${SSH_ORIGINAL_COMMAND:-}'"; exit 1 ;;
    esac
    ;;
  status)
    dc ps
    pm2 list
    echo -n "API:      "; curl -fsS -m 5 "$API_HEALTH_URL" && echo || echo "DOWN"
    code="$(frontend_code)"
    if frontend_up; then echo "Frontend: up (HTTP $code)"; else echo "Frontend: DOWN (HTTP $code)"; fi
    ;;
  logs)     dc logs -f --tail=200 "${2:-api}" ;;
  backup)
    mkdir -p "$BACKUP_DIR"
    file="$BACKUP_DIR/kossti-$(date +%F-%H%M).dump"
    dc exec -T postgres pg_dump -U "$(db_var DB_USER)" -Fc "$(db_var DB_NAME)" > "$file"
    find "$BACKUP_DIR" -name 'kossti-*.dump' -mtime +14 -delete
    echo "Saved $file"
    ;;
  list-backups)
    ls -lht "$BACKUP_DIR"/*.dump 2>/dev/null || echo "No backups in $BACKUP_DIR"
    ;;
  test-restore)
    # Restores a backup into a temporary database, counts rows, deletes it.
    # The live database is not touched.
    file="${2:-$(ls -t "$BACKUP_DIR"/kossti-*.dump 2>/dev/null | head -1)}"
    [ -s "$file" ] || { echo "Backup file missing or empty: $file"; exit 1; }
    u="$(db_var DB_USER)"
    echo "Testing $file ..."
    dc exec -T postgres dropdb -U "$u" --if-exists kossti_restore_test
    dc exec -T postgres createdb -U "$u" kossti_restore_test
    dc exec -T postgres pg_restore -U "$u" -d kossti_restore_test --no-owner --no-privileges < "$file"
    dc exec -T postgres psql -U "$u" -d kossti_restore_test -c \
      "select (select count(*) from products) as products, (select count(*) from users) as users, (select count(*) from product_reviews) as reviews;"
    dc exec -T postgres dropdb -U "$u" kossti_restore_test
    echo "OK: backup can be restored."
    ;;
  restore)
    # Replaces ALL data in the live database with a backup file.
    file="${2:-}"
    [ -n "$file" ] || { echo "Usage: $0 restore /root/backups/kossti-YYYY-MM-DD-HHMM.dump  (see: $0 list-backups)"; exit 1; }
    [ -s "$file" ] || { echo "Backup file missing or empty: $file"; exit 1; }
    dc exec -T postgres pg_restore --list < "$file" >/dev/null || { echo "Not a valid backup file: $file"; exit 1; }
    u="$(db_var DB_USER)"; d="$(db_var DB_NAME)"
    echo "This REPLACES all data in database '$d' with: $file"
    read -r -p "Type YES to continue: " ok
    [ "$ok" = "YES" ] || { echo "Cancelled."; exit 1; }
    echo "1/4 Safety backup of the current data..."
    mkdir -p "$BACKUP_DIR"
    safety="$BACKUP_DIR/before-restore-$(date +%F-%H%M).dump"
    dc exec -T postgres pg_dump -U "$u" -Fc "$d" > "$safety"
    echo "    saved $safety"
    maint_start   # the watchdog must not restart the API meanwhile
    trap 'echo "RESTORE FAILED. Put the old data back with: $0 restore $safety"' ERR
    echo "2/4 Stopping the API..."
    dc stop api
    echo "3/4 Restoring..."
    dc exec -T postgres psql -U "$u" -d "$d" -v ON_ERROR_STOP=1 -c "drop schema public cascade; create schema public;"
    dc exec -T postgres pg_restore -U "$u" -d "$d" --no-owner --no-privileges < "$file"
    echo "4/4 Starting the API..."
    dc start api
    trap - ERR
    dc exec -T postgres psql -U "$u" -d "$d" -c "select count(*) as products from products;"
    echo "Done. To undo: $0 restore $safety"
    ;;
  watchdog)
    # Run from cron every few minutes: restarts whatever is not answering.
    if [ -e "$MAINT_LOCK" ]; then
      # A deploy/restore normally takes minutes; a lock older than 30 min is stale.
      if [ -n "$(find "$MAINT_LOCK" -mmin +30)" ]; then
        rm -f "$MAINT_LOCK"
      else
        echo "$(date '+%F %T') deploy/restore in progress, skipping"
        return 0
      fi
    fi
    if ! curl -fsS -m 10 "$API_HEALTH_URL" >/dev/null; then
      echo "$(date '+%F %T') API down, restarting"
      dc up -d
      dc restart api
    fi
    if ! frontend_up 10; then
      echo "$(date '+%F %T') Frontend down, restarting"
      pm2 restart "$FRONTEND_PM2_NAME" --update-env
    fi
    ;;
  *)
    echo "Usage: $0 {start|stop|restart|restart-all|deploy|deploy-web|status|logs [api|postgres]|backup|list-backups|test-restore [FILE]|restore FILE|watchdog}"
    ;;
esac
}

main "$@"; exit $?
