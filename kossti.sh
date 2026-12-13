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
# docker compose with a time limit, so a hanging Docker cannot block cron forever.
dct() { timeout "${DCT_TIMEOUT:-180}" docker compose --env-file .env.production -f docker-compose.prod.yml "$@"; }
# One line with memory / swap / disk, written into the watchdog log on every restart.
snapshot() {
  local mem swap disk
  mem="$(free -m | awk '/^Mem:/{print $7" MB RAM available of "$2}')"
  swap="$(free -m | awk '/^Swap:/{print $3"/"$2" MB swap used"}')"
  disk="$(df -h / | awk 'NR==2{print $5" disk used"}')"
  echo "          state: $mem, $swap, $disk"
}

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
    docker builder prune -f --filter until=168h >/dev/null || true   # old build cache fills the disk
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
    exec 9>/tmp/kossti-watchdog.run
    flock -n 9 || return 0   # previous run still busy: skip
    if [ -e "$MAINT_LOCK" ]; then
      # A deploy/restore normally takes minutes; a lock older than 30 min is stale.
      if [ -n "$(find "$MAINT_LOCK" -mmin +30)" ]; then
        rm -f "$MAINT_LOCK"
      else
        echo "$(date '+%F %T') deploy/restore in progress, skipping"
        return 0
      fi
    fi
    # Docker itself not answering (every docker command hangs): restart the
    # Docker service. At most once per 30 minutes, so it can never loop.
    if ! timeout 30 docker info >/dev/null 2>&1; then
      stamp=/tmp/kossti-docker-restart.stamp
      if [ -z "$(find "$stamp" -mmin -30 2>/dev/null)" ]; then
        echo "$(date '+%F %T') Docker not responding, restarting the Docker service"
        snapshot
        touch "$stamp"
        systemctl restart docker || true
        sleep 20
      else
        echo "$(date '+%F %T') Docker still not responding (restarted <30 min ago), waiting"
        return 0
      fi
    fi
    if ! curl -fsS -m 10 "$API_HEALTH_URL" >/dev/null; then
      echo "$(date '+%F %T') API down, restarting"
      snapshot
      dct up -d || true
      dct restart api || true
    fi
    if ! frontend_up 10; then
      echo "$(date '+%F %T') Frontend down, restarting"
      snapshot
      pm2 restart "$FRONTEND_PM2_NAME" --update-env
    fi
    ;;
  doctor)
    # Collects everything needed to find out why the server went down.
    (
    set +e +o pipefail
    echo "=== Uptime and reboots (did the whole VPS restart?)"
    uptime; last -x reboot shutdown 2>/dev/null | head -6
    echo; echo "=== Memory: look at 'available'. Swap 0B = no safety net"
    free -h; swapon --show
    echo; echo "=== Disk (problems start above ~90%)"
    df -h /
    echo; echo "=== Docker disk usage (RECLAIMABLE can be cleaned)"
    timeout 60 docker system df || echo "!!! docker is not responding"
    echo; echo "=== Containers: exit=137 or OOMKilled=true means killed (usually out of memory)"
    for n in $(timeout 30 docker ps -aq); do
      timeout 10 docker inspect -f '{{.Name}}  {{.State.Status}}  exit={{.State.ExitCode}}  OOMKilled={{.State.OOMKilled}}  restarts={{.RestartCount}}  started={{.State.StartedAt}}' "$n"
    done
    echo; echo "=== Memory use per container"
    timeout 30 docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}'
    echo; echo "=== Biggest memory users (RSS in MB)"
    ps -eo pid,rss,comm --sort=-rss | awk 'NR==1{print "PID      MB  COMMAND"; next} NR<=10{printf "%-7s %5d  %s\n",$1,$2/1024,$3}'
    echo; echo "=== Out-of-memory kills in the kernel log (last 7 days)"
    (journalctl -k --since "7 days ago" --no-pager 2>/dev/null || dmesg -T 2>/dev/null) \
      | grep -i -E "out of memory|oom-kill|killed process" | tail -15
    echo "(nothing above = no out-of-memory kills found)"
    echo; echo "=== Docker service warnings/errors (last 3 days)"
    journalctl -u docker --since "3 days ago" --no-pager -p warning 2>/dev/null | tail -20
    echo; echo "=== Docker starts on boot? (want: enabled enabled active)"
    systemctl is-enabled docker containerd; systemctl is-active docker
    echo; echo "=== Watchdog: last actions"
    tail -20 /var/log/kossti-watchdog.log 2>/dev/null || echo "no watchdog log yet"
    echo; echo "=== Frontend (PM2)"
    pm2 describe "$FRONTEND_PM2_NAME" 2>/dev/null | grep -E "restarts|uptime|unstable"
    )
    ;;
  *)
    echo "Usage: $0 {start|stop|restart|restart-all|deploy|deploy-web|status|logs [api|postgres]|backup|list-backups|test-restore [FILE]|restore FILE|watchdog|doctor}"
    ;;
esac
}

main "$@"; exit $?
