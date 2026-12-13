# Deploying Kossti on the Contabo VPS

This guide installs the Go API and its PostgreSQL database on the Contabo VPS with Docker Compose, next to the Next.js frontend that already runs there under PM2. It also covers what to do when the site goes offline.

```
Internet → Nginx ─┬─ kossti.com     → 127.0.0.1:3000  Next.js (PM2, /var/www/kossti)
                  └─ api.kossti.com → 127.0.0.1:8080  Go API (Docker, /var/www/kossti-api)
                                                        └─ PostgreSQL 17 (Docker, not exposed)
```

| Part | Where | Runs with |
|---|---|---|
| Frontend | `/var/www/kossti` | PM2, process name `kossti` |
| Backend | `/var/www/kossti-api` | Docker Compose service `api` |
| Database | Docker volume `kossti-api_pgdata` | Docker Compose service `postgres` |

Files used:

- `docker-compose.prod.yml`: the production stack. The database has no public port, and the API listens on `127.0.0.1` only.
- `kossti.sh`: helper for start, restart, deploy, status, logs, backup and the watchdog.
- `.env.production`: secrets. It is git-ignored, so create it by hand on the server.

---

## When the site is offline

SSH in and run:

```bash
/var/www/kossti-api/kossti.sh status
```

That shows the containers, PM2 and whether each part answers. Then:

| Symptom | Fix |
|---|---|
| API shows `DOWN` | `/var/www/kossti-api/kossti.sh restart` |
| Frontend shows `DOWN` | `pm2 restart kossti --update-env` |
| Both down, or not sure | `/var/www/kossti-api/kossti.sh restart-all` |
| Browser shows **502 Bad Gateway** | The app behind Nginx is down; use the fixes above |
| Nothing loads at all | `systemctl status nginx`, then `nginx -t && systemctl restart nginx` |
| Containers are missing after a reboot | `/var/www/kossti-api/kossti.sh start` |

To find out **why** it went down:

```bash
/var/www/kossti-api/kossti.sh logs          # API logs
/var/www/kossti-api/kossti.sh logs postgres # database logs
pm2 logs kossti --lines 100                 # frontend logs
cat /var/log/kossti-watchdog.log            # automatic restarts (see step 9)
free -h && df -h                            # out of memory or disk?
```

Running out of memory or disk is the most common reason for both apps stopping at once.

---

## Installation (one time)

### 1. Prerequisites

Docker, Nginx, Node.js and PM2 are already installed for the frontend. Check:

```bash
docker --version && docker compose version
nginx -v
pm2 -v
```

If `docker compose` is missing: `apt install docker-compose-plugin`.

### 2. Make the frontend survive reboots

If this was never done, the frontend stays offline after every VPS reboot:

```bash
pm2 startup        # run the command it prints, if it prints one
pm2 save
```

### 3. Clone the backend

Do not put a GitHub token in the clone URL. Use an SSH deploy key (GitHub repo → Settings → Deploy keys) or `gh auth login`.

```bash
cd /var/www
git clone git@github.com:monijaman/gocrit_server.git kossti-api
cd kossti-api
chmod +x kossti.sh
```

### 4. Create `.env.production`

```bash
nano /var/www/kossti-api/.env.production
```

```env
GO_ENV=production
PORT=8080

DB_USER=kossti
DB_PASSWORD=CHANGE_ME
DB_NAME=kossti
DB_SSLMODE=disable

JWT_SECRET=CHANGE_ME

S3_BUCKET=kossti
AWS_REGION=ap-southeast-1
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
OPENAI_API_KEY=...
```

- Generate each `CHANGE_ME` with `openssl rand -hex 32`.
- Do **not** set `DATABASE_URL`: the server prefers it over the `DB_*` values.
- `DB_HOST` and `DB_PORT` are set by `docker-compose.prod.yml`, so leave them out.
- Use `JWT_SECRET` from Railway if existing users should stay logged in.

```bash
chmod 600 .env.production
```

### 5. Start the database

```bash
./kossti.sh start
docker compose --env-file .env.production -f docker-compose.prod.yml ps   # postgres should be "healthy"
```

The API may restart a few times until the data is imported; that is fine.

### 6. Copy the data from Railway

Get the **public** connection URL of the Railway PostgreSQL database from the Railway dashboard (Postgres service → Connect). Then:

```bash
cd /var/www/kossti-api

# dump Railway (postgres:17 matches Railway's server version)
docker run --rm -v "$PWD":/backup postgres:17 \
  pg_dump "RAILWAY_PUBLIC_DATABASE_URL" -Fc --no-owner --no-privileges -f /backup/railway.dump

# restore into the VPS database
docker compose --env-file .env.production -f docker-compose.prod.yml exec -T postgres \
  pg_restore -U kossti -d kossti --no-owner --no-privileges < railway.dump

rm railway.dump
```

Check that the data arrived:

```bash
docker compose --env-file .env.production -f docker-compose.prod.yml exec postgres \
  psql -U kossti -d kossti -c "select count(*) from products;"
```

**Starting from an empty database instead:** skip the dump and run the migrations and seeders against the container (see section 5 of `readme.md`).

### 7. Start the API

```bash
./kossti.sh restart
./kossti.sh logs                     # look for "Server ready and accepting connections"
curl http://127.0.0.1:8080/health    # {"status":"ok"}
```

### 8. Connect the frontend and add the API domain

**Frontend:** `API_URL` is read on the server side, so no rebuild is needed:

```bash
nano /var/www/kossti/.env          # API_URL=http://127.0.0.1:8080
pm2 restart kossti --update-env
pm2 save
```

**Public API domain** (needed by the Flutter app): in Hostinger DNS add an A record `api → VPS_IP`, then create `/etc/nginx/sites-available/kossti-api`:

```nginx
server {
    listen 80;
    server_name api.kossti.com;
    client_max_body_size 10M;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 60s;
    }
}
```

```bash
ln -s /etc/nginx/sites-available/kossti-api /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx
certbot --nginx -d api.kossti.com
curl https://api.kossti.com/health
```

Then add `https://api.kossti.com` to the backend CORS settings if needed, and change the Flutter app's base URL from the Railway URL to `https://api.kossti.com`.

### 9. Automatic restart and daily backup

Docker restarts the containers if they crash or the VPS reboots (`restart: always`). The watchdog also catches the case where a process is running but no longer answering, and restarts it.

```bash
mkdir -p /root/backups
crontab -e
```

Add:

```cron
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * /var/www/kossti-api/kossti.sh watchdog >> /var/log/kossti-watchdog.log 2>&1
30 3 * * *  /var/www/kossti-api/kossti.sh backup   >> /var/log/kossti-backup.log 2>&1
```

Backups are kept for 14 days in `/root/backups`. Copy them off the server from time to time, for example to S3 or to your PC with `scp`.

Keep Railway running for a day or two until the VPS has run without problems, then switch it off.

---

## Day-to-day commands

| Task | Command |
|---|---|
| Deploy new backend code | `/var/www/kossti-api/kossti.sh deploy` |
| Deploy new frontend code | `cd /var/www/kossti && git pull && npm install && npm run build && pm2 restart kossti` |
| Restart the backend | `/var/www/kossti-api/kossti.sh restart` |
| Restart everything | `/var/www/kossti-api/kossti.sh restart-all` |
| Status of everything | `/var/www/kossti-api/kossti.sh status` |
| Backend logs | `/var/www/kossti-api/kossti.sh logs` |
| Backup now | `/var/www/kossti-api/kossti.sh backup` |
| Open a database shell | `cd /var/www/kossti-api && docker compose --env-file .env.production -f docker-compose.prod.yml exec postgres psql -U kossti -d kossti` |

### Restore a backup

```bash
cd /var/www/kossti-api
docker compose --env-file .env.production -f docker-compose.prod.yml stop api
docker compose --env-file .env.production -f docker-compose.prod.yml exec -T postgres \
  pg_restore -U kossti -d kossti --clean --if-exists --no-owner < /root/backups/kossti-YYYY-MM-DD-HHMM.dump
./kossti.sh start
```

### Notes

- Never run `docker compose down -v`: `-v` deletes the database volume.
- `kossti.sh: /usr/bin/env: 'bash\r'` means the script got Windows line endings. Fix with `sed -i 's/\r$//' kossti.sh`.
- The local development `docker-compose.yml` (password `root`, public port 5428) is for your PC only. Do not use it on the VPS.
