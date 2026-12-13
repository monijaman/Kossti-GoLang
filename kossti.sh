#!/usr/bin/env bash
# Kossti VPS helper. Run from anywhere: /var/www/kossti-api/kossti.sh <command>
# See Readme/VPS_DEPLOYMENT.md.
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FRONTEND_PM2_NAME="${FRONTEND_PM2_NAME:-kossti}"
FRONTEND_URL="${FRONTEND_URL:-http://127.0.0.1:3000}"
API_HEALTH_URL="${API_HEALTH_URL:-http://127.0.0.1:8080/health}"
BACKUP_DIR="${BACKUP_DIR:-/root/backups}"

cd "$APP_DIR"
dc() { docker compose --env-file .env.production -f docker-compose.prod.yml "$@"; }
db_var() { grep -E "^$1=" .env.production | head -1 | cut -d= -f2-; }

case "${1:-help}" in
  start)    dc up -d ;;
  stop)     dc stop ;;
  restart)  dc restart api ;;
  restart-all)
    dc restart
    pm2 restart "$FRONTEND_PM2_NAME" --update-env
    ;;
  deploy)
    git pull
    dc up -d --build api
    docker image prune -f >/dev/null
    ;;
  status)
    dc ps
    pm2 list
    echo -n "API:      "; curl -fsS -m 5 "$API_HEALTH_URL" && echo || echo "DOWN"
    echo -n "Frontend: "; curl -fsS -m 5 -o /dev/null -w "%{http_code}\n" "$FRONTEND_URL" || echo "DOWN"
    ;;
  logs)     dc logs -f --tail=200 "${2:-api}" ;;
  backup)
    mkdir -p "$BACKUP_DIR"
    file="$BACKUP_DIR/kossti-$(date +%F-%H%M).dump"
    dc exec -T postgres pg_dump -U "$(db_var DB_USER)" -Fc "$(db_var DB_NAME)" > "$file"
    find "$BACKUP_DIR" -name 'kossti-*.dump' -mtime +14 -delete
    echo "Saved $file"
    ;;
  watchdog)
    # Run from cron every few minutes: restarts whatever is not answering.
    if ! curl -fsS -m 10 "$API_HEALTH_URL" >/dev/null; then
      echo "$(date '+%F %T') API down, restarting"
      dc up -d
      dc restart api
    fi
    if ! curl -fsS -m 10 -o /dev/null "$FRONTEND_URL"; then
      echo "$(date '+%F %T') Frontend down, restarting"
      pm2 restart "$FRONTEND_PM2_NAME" --update-env
    fi
    ;;
  *)
    echo "Usage: $0 {start|stop|restart|restart-all|deploy|status|logs [api|postgres]|backup|watchdog}"
    ;;
esac
