# Kossti on the Contabo VPS

How the Kossti backend, database and frontend run on the Contabo VPS, how they were installed, and what every command means.

- [0. Cheat sheet: every command, by situation](#0-cheat-sheet-every-command-by-situation)
- [1. How it is set up](#1-how-it-is-set-up)
- [2. When the site is offline](#2-when-the-site-is-offline)
- [2A. Server or Docker keeps going down](#2a-server-or-docker-keeps-going-down)
- [3. Day-to-day commands](#3-day-to-day-commands)
- [3A. Database backup and restore](#3a-database-backup-and-restore)
- [4. Installation log: what was done, step by step](#4-installation-log-what-was-done-step-by-step)
- [5. Remaining setup](#5-remaining-setup)
- [6. Command dictionary](#6-command-dictionary)
- [7. Problems we hit and their fixes](#7-problems-we-hit-and-their-fixes)
- [8. GitHub Actions: automatic deploy](#8-github-actions-automatic-deploy)
- [9. GitHub token cleanup, Git Bash vs PowerShell](#9-github-token-cleanup-git-bash-vs-powershell)

---

## 0. Cheat sheet: every command, by situation

Short version of the whole guide. `bash` blocks run **on the VPS** (log in with `ssh root@VPS_IP`). `powershell` blocks run **in PowerShell on the Windows PC**.

**Facts to remember**

| What | Value |
|---|---|
| Frontend | `/var/www/kossti`, PM2 name `kossti`, port 3000 |
| Backend | `/var/www/kossti-api`, Docker service `api`, port **8090** (8080 inside the container) |
| Database | Docker service `postgres`, user `kossti`, db `kossti`, volume `kossti-api_pgdata` |
| Secrets | `/var/www/kossti-api/.env.production` (`.env` is a shortcut to it) |
| Backups | `/root/backups`, nightly 03:30, kept 14 days |
| Not ours, do not touch | Java program on port 8080, `mortalbook-*`, `fb-outlet-*` containers |
| `curl` to the site gives 403 | Normal: anti-scraper protection. Test the site in a browser. |

### Site is down or slow

```bash
cd /var/www/kossti-api
./kossti.sh status                 # API: ok? Frontend: up (HTTP 403) = fine
./kossti.sh restart                # restart the API only
pm2 restart kossti --update-env    # restart the frontend only
./kossti.sh restart-all            # restart API + database + frontend
./kossti.sh start                  # containers missing (e.g. after reboot)
pm2 restart all                    # restart every PM2 app
systemctl status nginx             # nothing loads at all?
nginx -t && systemctl restart nginx
```

### Server or Docker went down (details: section 2A)

```bash
/var/www/kossti-api/kossti.sh doctor > /root/doctor-$(date +%F-%H%M).txt 2>&1   # run FIRST, before restarting
cat /root/doctor-*.txt | less                    # read it (q to quit)
systemctl restart docker                         # Docker hangs: restarts ALL containers of ALL projects
cd /var/www/kossti-api && ./kossti.sh start      # then make sure Kossti is up
./kossti.sh status
```

### Find out why

```bash
./kossti.sh logs                   # API log (Ctrl+C to exit)
./kossti.sh logs postgres          # database log
pm2 logs kossti --lines 100        # frontend log
cat /var/log/kossti-watchdog.log   # automatic restarts
free -h                            # memory full?
df -h                              # disk full?
pm2 list                           # ↺ rising by itself = frontend crashing
docker compose -f docker-compose.prod.yml ps -a                   # container status, incl. stopped
docker compose -f docker-compose.prod.yml logs --tail=50 postgres # why postgres stopped
curl http://127.0.0.1:8090/health  # {"status":"ok"} = API fine
```

### What is running / which port is used

```bash
pm2 list                           # Node apps
pm2 show kossti                    # details, "exec cwd" = folder
docker ps                          # running containers
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}'
ss -ltnp                           # every port and its program
ss -ltnp | grep ':8090'            # who uses port 8090 (nothing = free)
systemctl list-units --type=service | grep -i -E "kossti|crit|go"   # services
curl -4 ifconfig.me                # this server's public IP
```

### Update the code

```bash
# backend
cd /var/www/kossti-api && ./kossti.sh deploy     # git pull + rebuild + restart

# frontend
cd /var/www/kossti
git pull origin main && npm install && npm run build
pm2 restart kossti && pm2 save
```

Commit from the PC first:

```powershell
cd I:\GO\kossti\gocrit_server
git add <files>
git add --chmod=+x kossti.sh
git commit -m "message"
git push
```

### Copy files between PC and VPS

```powershell
scp docker-compose.prod.yml kossti.sh .dockerignore root@VPS_IP:/var/www/kossti-api/   # PC -> VPS
scp root@VPS_IP:/root/backups/kossti-YYYY-MM-DD-HHMM.dump C:\Backups\                 # VPS -> PC
```

```bash
sed -i 's/\r$//' kossti.sh && chmod +x kossti.sh   # after copying a script from Windows
cat > kossti.sh <<'SCRIPT'                         # or write a file directly on the VPS
...content...
SCRIPT
```

### Database

```bash
cd /var/www/kossti-api
docker compose -f docker-compose.prod.yml exec postgres psql -U kossti -d kossti   # SQL shell, \q to exit
docker compose -f docker-compose.prod.yml exec postgres psql -U kossti -d kossti -c "select count(*) from products;"
```

### Backup and restore (details: section 3A)

```bash
cd /var/www/kossti-api
./kossti.sh backup                                 # backup now (also runs every night at 03:30)
./kossti.sh list-backups                           # all backups, newest first
./kossti.sh test-restore                           # check the newest backup works (live data untouched)
./kossti.sh test-restore /root/backups/FILE.dump   # check a specific backup
./kossti.sh restore /root/backups/FILE.dump        # REPLACE live data (asks YES, saves a safety copy first)
./kossti.sh restore /root/backups/before-restore-DATE.dump   # undo the last restore
```

```powershell
scp root@VPS_IP:/root/backups/FILE.dump C:\Backups\        # copy a backup to the PC (do weekly)
scp C:\Backups\FILE.dump root@VPS_IP:/root/backups/        # put a PC copy back on the VPS
```

### Settings (.env.production)

```bash
nano /var/www/kossti-api/.env.production       # edit (Ctrl+O Enter saves, Ctrl+X exits)
./kossti.sh restart                            # apply changes
grep -E '^DB_' .env.production                 # show DB settings
cat -A .env.production | grep DB_              # ^M at line end = Windows endings
sed -i 's/\r$//' .env.production               # fix them
chmod 600 .env.production                      # only root can read
ls -la .env .env.production                    # .env -> .env.production must exist
ln -sf .env.production .env                    # recreate the shortcut
docker compose -f docker-compose.prod.yml config | grep POSTGRES_   # check values are read
openssl rand -hex 32                           # new random password/secret
sed -i "s/^DB_PASSWORD=.*/DB_PASSWORD=$(openssl rand -hex 32)/" .env.production   # only before first DB start!
sed -i 's/^JWT_SECRET=.*/JWT_SECRET=NEW_SECRET/' .env.production
nano /var/www/kossti/.env                      # frontend: API_URL=http://127.0.0.1:8090
pm2 restart kossti --update-env                # apply frontend env changes
```

### Port already in use

```bash
ss -ltnp | grep ':8080'                        # who has it
docker stop NAME && docker update --restart=no NAME   # only if it is an old Kossti container
kill PID                                       # only if it is an old Kossti process
sed -i 's/127\.0\.0\.1:8080:8080/127.0.0.1:8090:8080/' docker-compose.prod.yml   # or move Kossti
sed -i 's#http://127.0.0.1:8080/health#http://127.0.0.1:8090/health#' kossti.sh
```

### Reboot-proofing, cron, HTTPS

```bash
pm2 startup && pm2 save                        # frontend starts on boot
crontab -e                                     # edit jobs (lines in section 5.4)
crontab -l                                     # list jobs
./kossti.sh watchdog                           # run the check by hand (silent = all up)
ln -s /etc/nginx/sites-available/kossti-api /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx
certbot --nginx -d api.kossti.com
curl https://api.kossti.com/health
```

### Copy data from Railway again (only before go-live; it replaces VPS data)

```bash
cd /var/www/kossti-api
RAILWAY_URL='postgresql://postgres:PASSWORD@switchyard.proxy.rlwy.net:PORT/railway?sslmode=require'
echo "$RAILWAY_URL"
docker run --rm postgres:17 psql "$RAILWAY_URL" -c "select count(*) from products;"
rm -f kossti.dump
docker run --rm -v "$PWD":/backup postgres:17 pg_dump --dbname="$RAILWAY_URL" -Fc --no-owner --no-privileges -f /backup/kossti.dump
ls -lh kossti.dump                              # must be MB, not 0
docker compose -f docker-compose.prod.yml exec -T postgres pg_restore -U kossti -d kossti --no-owner --no-privileges < kossti.dump
rm kossti.dump && unset RAILWAY_URL
```

### Automatic deploy (GitHub Actions, details: section 8)

Push to `main` on GitHub = deploy. Backend repo `gocrit_server`, frontend repo `Kossti-Client` (local folder `crit_client`).

```bash
cd /var/www/kossti-api
./kossti.sh deploy           # deploy backend by hand (same as GitHub does)
./kossti.sh deploy-web       # deploy frontend by hand
ssh -i /root/.ssh/github_actions root@localhost status   # test the GitHub key (only while the private key is still on the VPS)
cat /root/.ssh/authorized_keys                           # keys allowed to log in
```

GitHub → repo → **Actions** tab: see each deploy, its log, and the **Run workflow** button to deploy again. Failed run → **Re-run all jobs** after fixing a secret.

```bash
# PC, Git Bash: always commit before push, otherwise nothing is deployed
cd /i/GO/kossti/gocrit_server
git status && git add <files> && git commit -m "message" && git push origin main
git log --oneline -1 origin/main      # GitHub has the newest commit?
```

Secrets (per repo, both need all 4): `SSH_HOST`, `SSH_USER`, `SSH_PRIVATE_KEY`, `SSH_KNOWN_HOSTS`. Section 8, steps 4–5.

```bash
ssh-keyscan -t ed25519,ecdsa,rsa VPS_IP 2>/dev/null | grep -v '^#'   # → SSH_KNOWN_HOSTS
grep -c 'kossti.sh ci' /root/.ssh/authorized_keys                    # GitHub key installed? (1)
```

### Reset a broken, EMPTY database (deletes all data)

```bash
docker compose -f docker-compose.prod.yml down -v
docker compose -f docker-compose.prod.yml up -d postgres
docker compose -f docker-compose.prod.yml ps       # wait for (healthy)
```

### Never

- `docker compose down -v` when the database has real data.
- Put the Railway URL/password into `.env.production`.
- Run PowerShell (PC) commands such as `scp ... I:\...` in the VPS terminal.
- Stop the Java program, `mortalbook-*` or `fb-outlet-*`.
- Put a GitHub token in a git URL.
- Edit code directly on the VPS: the next deploy overwrites it with GitHub `main`.

---

## 1. How it is set up

### Current status

| Item | Status |
|---|---|
| Backend API in Docker on the VPS (port 8090) | ✅ running, healthy (2026-12-13) |
| PostgreSQL 17 in Docker, all data copied from Railway | ✅ 28 tables, 2255 products, verified |
| Frontend (PM2 `kossti`) uses the VPS API (`API_URL=http://127.0.0.1:8090`) | ✅ |
| `kossti.sh` with status / backup / restore / deploy / watchdog | ✅ installed on the VPS |
| Backup tested (`test-restore`) | ✅ 2255 products / 9 users / 1158 reviews |
| GitHub Actions deploy, backend `gocrit_server` | ✅ working (2026-12-14) |
| GitHub Actions deploy, frontend `Kossti-Client` | ✅ working (2026-12-14) |
| GitHub token removed from git URLs, `.git-credentials` | ✅ PC + VPS clean (section 9) |
| Nightly backup + watchdog in cron (section 5.4) | check with `crontab -l` |
| Frontend starts after reboot (`pm2 startup` + `pm2 save`, section 5.3) | check with `systemctl status pm2-root` |
| `api.kossti.com` (Nginx + HTTPS) for the Flutter app (section 5.5) | to do |
| Flutter app base URL → `https://api.kossti.com` | to do |
| Old full-access key removed from `authorized_keys` (section 8, step 6) | check |
| Railway database password changed (section 5.6) | to do |
| Railway | still running with the old data (kept on purpose) |


```
Internet → Nginx ─┬─ kossti.com     → 127.0.0.1:3000  Next.js frontend (PM2)
                  └─ api.kossti.com → 127.0.0.1:8090  Go API (Docker)
                                                        └─ PostgreSQL 17 (Docker, not reachable from the internet)
```

| Part | Folder on the VPS | Runs with | Name |
|---|---|---|---|
| Frontend (Next.js) | `/var/www/kossti` | PM2 | `kossti` |
| Backend (Go API) | `/var/www/kossti-api` | Docker Compose | service `api` |
| Database (PostgreSQL 17) | Docker volume `kossti-api_pgdata` | Docker Compose | service `postgres` |

Files in `/var/www/kossti-api`:

| File | What it is |
|---|---|
| `docker-compose.prod.yml` | Describes the two containers (`postgres`, `api`): which image, which settings, which ports, restart automatically. |
| `.env.production` | The secrets and settings (DB user/password, JWT secret, AWS keys). Not in git, created by hand on the server. |
| `.env` | A shortcut (symlink) to `.env.production`. Docker Compose reads `.env` automatically, so commands work without `--env-file`. |
| `kossti.sh` | Helper script: `start`, `stop`, `restart`, `restart-all`, `deploy`, `status`, `logs`, `backup`, `watchdog`. |
| `uploads/` | Files served at `/uploads`, kept outside the container so they survive rebuilds. |

The VPS also runs other projects (mortalbook, fb-outlet, and a Java program on port 8080). Do not stop or change them. Kossti uses ports 3000 (frontend) and 8090 (API, inside the container it is still 8080).

The Railway database still exists and was not changed. It was only read from to copy the data.

---

## 2. When the site is offline

```bash
ssh root@YOUR_VPS_IP
/var/www/kossti-api/kossti.sh status
```

`status` shows the containers, PM2, and whether the API and the frontend answer. Then:

| What you see | What to run |
|---|---|
| `API: DOWN` | `/var/www/kossti-api/kossti.sh restart` |
| `Frontend: DOWN (HTTP 000 or 5xx)` | `pm2 restart kossti --update-env` |
| `Frontend: up (HTTP 403)` | Normal. The site's anti-scraper protection blocks `curl`; the frontend is working. |
| Both down, or not sure | `/var/www/kossti-api/kossti.sh restart-all` |
| Containers missing (after a reboot) | `/var/www/kossti-api/kossti.sh start` |
| Browser shows **502 Bad Gateway** | Nginx works, but the app behind it is down. Use the rows above. |
| Nothing loads at all | `systemctl status nginx`, then `nginx -t && systemctl restart nginx` |

Find out **why** it went down:

```bash
/var/www/kossti-api/kossti.sh logs            # API logs (Ctrl+C to exit)
/var/www/kossti-api/kossti.sh logs postgres   # database logs
pm2 logs kossti --lines 100                   # frontend logs
cat /var/log/kossti-watchdog.log              # automatic restarts (after section 5.4)
free -h                                       # memory: is "available" near 0?
df -h                                         # disk: is / at 100%?
```

Running out of memory or disk is the most common reason for everything stopping at once.

In `pm2 list`, the `↺` column counts restarts of the frontend. Your own `pm2 restart` commands count too, but if the number keeps rising by itself, the app is crashing: check `pm2 logs kossti --lines 100`.

The site cannot be tested with `curl` from the server: its anti-scraper protection answers `403 Blocked` to curl. Test the frontend in a browser; `kossti.sh status` treats 403 as "up".

---

## 2A. Server or Docker keeps going down

If the site goes down again and again and you have to restart Docker, find out **why**: restarting only hides the cause. This VPS also runs other projects (mortalbook with libretranslate, fb-outlet, a Java program), so one of **them** can bring everything down.

### Step 1: Collect the facts, right after it happens (before restarting)

```bash
/var/www/kossti-api/kossti.sh doctor > /root/doctor-$(date +%F-%H%M).txt 2>&1
cat /root/doctor-*.txt
```

`doctor` shows: reboots, memory and swap, disk, Docker disk use, every container's exit code / OOMKilled / restart count, memory per container, the biggest memory users, out-of-memory kills from the kernel log, Docker service errors, whether Docker starts on boot, the watchdog's last actions and the frontend restarts. It changes nothing.

If Docker does not answer at all, `doctor` still prints the non-Docker parts. Save the file, then restart (step 3).

### Step 2: Read the result

| `doctor` shows | Cause | Fix |
|---|---|---|
| `OOMKilled=true`, `exit=137`, or `Killed process ...` / `Out of memory` lines | **RAM full**: Linux killed a process | Add swap (A), check the biggest memory users, limit memory (C) |
| Swap `0B` | no safety net when RAM is full | Add swap (A) |
| Disk above ~90%, or big `RECLAIMABLE` in docker system df | **Disk full**: Docker and databases fail | Clean up (B) |
| `!!! docker is not responding`, or many errors under "Docker service" | Docker daemon hangs | The watchdog restarts it automatically now; set `live-restore` (D) |
| `last -x reboot` shows a reboot at that time | the whole VPS restarted (Contabo maintenance or a crash) | Make sure everything starts on boot (E) |
| `restarts=` high for one container | that container crashes in a loop | `docker logs --tail 100 NAME` |
| Watchdog log full of `API down` / `Frontend down` | Kossti itself crashing | `./kossti.sh logs`, `pm2 logs kossti` |

### Step 3: Restart (if needed)

```bash
systemctl restart docker                      # Docker hangs: restarts ALL containers (all projects)
cd /var/www/kossti-api && ./kossti.sh start   # make sure Kossti is up
./kossti.sh status
pm2 restart kossti --update-env               # only if the frontend is down too
```

### Automatic recovery (already in `kossti.sh watchdog`, every 5 minutes)

| Check | Action | Limit |
|---|---|---|
| `docker info` does not answer within 30 s | `systemctl restart docker` | at most once per 30 minutes (no loop) |
| API health does not answer | `docker compose up -d` + restart `api` | each command max 3 minutes |
| Frontend does not answer (403 counts as up) | `pm2 restart kossti` | |
| Deploy or restore running | does nothing | lock older than 30 min is ignored |

Every action writes a line plus the memory / swap / disk state at that moment into `/var/log/kossti-watchdog.log`, so later you can see whether RAM or disk was full when it happened:

```
2026-12-20 03:15:01 API down, restarting
          state: 112 MB RAM available of 7951, 2048/2048 MB swap used, 74% disk used
```

`docker restart` restarts the other projects' containers too. They come back by themselves if their compose files have `restart: always`/`unless-stopped`.

### Fixes

**A. Add swap** (only if `swapon --show` prints nothing). 4 GB swap file:

```bash
swapon --show                              # empty = no swap
fallocate -l 4G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab   # keep it after reboot
sysctl vm.swappiness=10                          # use swap only when RAM is nearly full
echo 'vm.swappiness=10' > /etc/sysctl.d/99-swappiness.conf
free -h                                          # Swap line now shows 4.0G
```

**B. Free disk space**

```bash
df -h /
docker system df                          # what Docker uses
docker image prune -a -f --filter until=168h   # images not used by any container, older than 7 days
docker builder prune -f                   # build cache (each deploy adds some; deploy now cleans >7 days)
journalctl --vacuum-size=200M             # shrink the system log
du -xh / --max-depth=2 2>/dev/null | sort -h | tail -15   # biggest folders
```

Do **not** use `docker system prune --volumes`: it can delete other projects' database volumes.

**C. Memory: who uses it, and limits**

```bash
docker stats --no-stream                  # memory per container
ps -eo pid,rss,comm --sort=-rss | head    # biggest processes (RSS in KB)
```

Kossti itself is small (Go API ~50–100 MB, Postgres a few hundred MB). If another project's container (e.g. `mortalbook-translate-1`, libretranslate) or the Java program uses most of the RAM, give it a memory limit in **that** project's compose file (`mem_limit: 1g`), or move it, after checking with its owner. To cap Kossti so it can never take RAM from the others, add to `docker-compose.prod.yml` under `api:` `mem_limit: 512m` and under `postgres:` `mem_limit: 1g`, then `./kossti.sh start`.

**D. Docker daemon settings:** containers keep running while Docker restarts (`live-restore`), and logs of **all** containers are size-limited:

```bash
cat /etc/docker/daemon.json 2>/dev/null   # if it exists, merge these keys into it instead
cat > /etc/docker/daemon.json <<'EOF'
{
  "live-restore": true,
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "5" }
}
EOF
systemctl reload docker                   # live-restore applies now; log limits apply to new containers
docker info | grep -i "live restore"      # Live Restore Enabled: true
```

**E. Everything starts after a VPS reboot**

```bash
systemctl enable docker containerd        # Docker on boot
pm2 startup && pm2 save                   # frontend on boot
systemctl is-enabled docker containerd    # enabled enabled
```

Kossti's containers have `restart: always`, so they start together with Docker.

---

## 3. Day-to-day commands

Run these from `/var/www/kossti-api` (`cd /var/www/kossti-api`).

| Task | Command |
|---|---|
| Status of everything | `./kossti.sh status` |
| Restart the backend | `./kossti.sh restart` |
| Restart backend + database + frontend | `./kossti.sh restart-all` |
| Deploy new backend code | `./kossti.sh deploy` (git pull + rebuild + restart) |
| Backend logs | `./kossti.sh logs` |
| Back up the database now | `./kossti.sh backup` (saved in `/root/backups`) |
| List backups | `./kossti.sh list-backups` |
| Test that a backup works | `./kossti.sh test-restore` |
| Restore a backup | `./kossti.sh restore /root/backups/FILE.dump` (section 3A) |
| Open a database shell | `docker compose -f docker-compose.prod.yml exec postgres psql -U kossti -d kossti` (type `\q` to exit) |
| Deploy new frontend code | `cd /var/www/kossti && git pull && npm install && npm run build && pm2 restart kossti` |

Backups and restores: see section 3A.

---

## 3A. Database backup and restore

### How backups are made

| | |
|---|---|
| **What** | The whole `kossti` database (all tables, data, indexes), made with `pg_dump -Fc` inside the postgres container. |
| **When** | Automatically every night at 03:30 (cron job from section 5.4), and whenever you run `./kossti.sh backup`. |
| **Where** | `/root/backups/kossti-YYYY-MM-DD-HHMM.dump` on the VPS. About 7.5 MB each. |
| **How long** | Nightly backups older than 14 days are deleted automatically. `before-restore-*.dump` files are kept until you delete them. |
| **Log** | `/var/log/kossti-backup.log` |
| **Not included** | Images (they are on S3) and `/var/www/kossti-api/uploads`. |

**Important:** these backups are on the same VPS. If the VPS itself is lost or broken, they are lost too. Copy a backup to your PC regularly (for example once a week):

```powershell
# PowerShell on the PC
mkdir C:\Backups -Force
scp root@VPS_IP:/root/backups/kossti-YYYY-MM-DD-HHMM.dump C:\Backups\
```

### Check that backups work

A backup is only useful if it can be restored. Test it now and then:

```bash
cd /var/www/kossti-api
./kossti.sh list-backups          # newest first; sizes should be similar (~7.5 MB), never 0
tail /var/log/kossti-backup.log   # "Saved ..." line for every night
./kossti.sh test-restore          # restores the newest backup into a temporary database,
                                  # prints products / users / reviews counts, then deletes it
```

`test-restore` never touches the live database.

### Restore: which situation are you in?

| Problem | What to do |
|---|---|
| Data was deleted or broken by mistake (e.g. products gone, bad admin edit) | Restore the newest backup from **before** the mistake: "Restore the whole database" below. |
| Only one table is broken | "Restore one table" below. |
| Database container won't start / volume broken | "Database is broken or empty" below. |
| The whole VPS is lost (new server) | "New server" below, using the copy on your PC. |
| A restore made things worse | `./kossti.sh restore /root/backups/before-restore-DATE.dump`. That is the copy taken just before the restore. |

### Restore the whole database

```bash
cd /var/www/kossti-api
./kossti.sh list-backups                                           # pick a file from BEFORE the problem
./kossti.sh test-restore /root/backups/kossti-2026-12-13-2009.dump # optional: check it first
./kossti.sh restore /root/backups/kossti-2026-12-13-2009.dump      # type YES when asked
```

What `restore` does, step by step:

1. Checks that the file exists, is not empty and is a valid backup.
2. Asks you to type `YES`.
3. Saves the current data to `/root/backups/before-restore-DATE.dump` (so you can undo).
4. Stops the API, so nobody writes during the restore. The watchdog leaves it alone while a restore runs.
5. Empties the database and loads the backup.
6. Starts the API again and prints the product count.

Anything saved after the backup was made (new reviews, users, products) is lost. Restoring an older backup always means going back in time.

If it prints `RESTORE FAILED`, run the undo command it shows. The same commands without the script:

```bash
cd /var/www/kossti-api
docker compose -f docker-compose.prod.yml exec -T postgres pg_dump -U kossti -Fc kossti > /root/backups/before-restore-manual.dump
docker compose -f docker-compose.prod.yml stop api
docker compose -f docker-compose.prod.yml exec -T postgres psql -U kossti -d kossti -c "drop schema public cascade; create schema public;"
docker compose -f docker-compose.prod.yml exec -T postgres pg_restore -U kossti -d kossti --no-owner --no-privileges < /root/backups/FILE.dump
docker compose -f docker-compose.prod.yml start api
```

### Restore one table

Example: only the `brands` table is broken. This restores that table's **data** from a backup into the live database:

```bash
cd /var/www/kossti-api
./kossti.sh backup                                                  # safety copy first
docker compose -f docker-compose.prod.yml stop api
docker compose -f docker-compose.prod.yml exec -T postgres psql -U kossti -d kossti -c "truncate table brands cascade;"
docker compose -f docker-compose.prod.yml exec -T postgres pg_restore -U kossti -d kossti --data-only --table=brands < /root/backups/FILE.dump
docker compose -f docker-compose.prod.yml start api
```

`truncate ... cascade` also empties tables that point to `brands` (e.g. `brand_translations`, `brand_category`), so restore those too by adding more `--table=NAME` options. If unsure, restore the whole database instead.

### Database is broken or empty

If the postgres container will not start, or the data is gone:

```bash
cd /var/www/kossti-api
docker compose -f docker-compose.prod.yml logs --tail=50 postgres   # read why first
./kossti.sh list-backups                                            # make sure a good backup exists!
docker compose -f docker-compose.prod.yml down -v                   # deletes the broken database volume
docker compose -f docker-compose.prod.yml up -d postgres
docker compose -f docker-compose.prod.yml ps                        # wait for (healthy)
docker compose -f docker-compose.prod.yml exec -T postgres pg_restore -U kossti -d kossti --no-owner --no-privileges < /root/backups/FILE.dump
./kossti.sh start
./kossti.sh status
```

`down -v` deletes the database. Only run it when you have checked that a backup file exists.

### New server (VPS lost)

1. Set up the new VPS with section 4 (clone, `.env.production`, `.env` shortcut, start postgres).
2. Copy your newest PC backup to it (PowerShell on the PC):

   ```powershell
   scp C:\Backups\kossti-YYYY-MM-DD-HHMM.dump root@NEW_VPS_IP:/root/
   ```

3. On the new VPS:

   ```bash
   cd /var/www/kossti-api
   docker compose -f docker-compose.prod.yml exec -T postgres pg_restore -U kossti -d kossti --no-owner --no-privileges < /root/kossti-YYYY-MM-DD-HHMM.dump
   ./kossti.sh start
   ```

4. Continue with section 5 (frontend, PM2, cron, Nginx).

Last resort: the old Railway database still has the data as of 2026-12-13 (section 4.5 copies it).

## 4. Installation log: what was done, step by step

This is the order that worked, with what each step does.

### 4.0 Check what is already on the VPS

```bash
ssh root@YOUR_VPS_IP
pm2 list                                                      # frontend: name is "kossti"
pm2 show kossti                                               # "exec cwd" = frontend folder (/var/www/kossti)
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}' # all containers and their ports
ss -ltnp                                                      # every port in use and which program uses it
```

### 4.1 Get the backend code onto the VPS

**On the PC, first time only:** remove the GitHub token from the git remote (revoke it on GitHub too: Settings → Developer settings → Tokens):

```powershell
cd I:\GO\kossti\gocrit_server
git remote -v                                                          # shows the remote URL
git remote set-url origin https://github.com/monijaman/gocrit_server.git
```

**On the VPS:** clone without a token in the URL (use an SSH deploy key, GitHub repo → Settings → Deploy keys, or `gh auth login`):

```bash
cd /var/www
git clone git@github.com:monijaman/gocrit_server.git kossti-api
cd kossti-api
```

The new files (`docker-compose.prod.yml`, `kossti.sh`, `.dockerignore`) were not in git yet, so they were copied from the PC with `scp` (run in PowerShell on the PC):

```powershell
cd I:\GO\kossti\gocrit_server
scp docker-compose.prod.yml kossti.sh .dockerignore root@YOUR_VPS_IP:/var/www/kossti-api/
```

Then on the VPS:

```bash
cd /var/www/kossti-api
sed -i 's/\r$//' kossti.sh     # remove Windows line endings
chmod +x kossti.sh             # allow running it as ./kossti.sh
```

**PC or VPS?** `scp` is run in **PowerShell on the Windows PC**, never in the VPS terminal (there it fails with `cd: I:GOkosstigocrit_server: No such file or directory`). Replace `YOUR_VPS_IP` with the real IP; to find it, run this on the VPS:

```bash
curl -4 ifconfig.me
```

**Without scp:** a file can also be written directly in the VPS terminal with a heredoc. Everything between the two `SCRIPT` lines is saved into the file:

```bash
cd /var/www/kossti-api
cat > kossti.sh <<'SCRIPT'
...paste the full content of kossti.sh from the repository here...
SCRIPT
chmod +x kossti.sh
./kossti.sh status
```

This is how the fixed `kossti.sh` (403 = frontend up) was installed.

Once these files are committed and pushed, `git pull` does the same. To commit them from the PC:

```powershell
cd I:\GO\kossti\gocrit_server
git add docker-compose.prod.yml kossti.sh .dockerignore .gitattributes Readme/VPS_DEPLOYMENT.md readme.md Readme/README.md
git add --chmod=+x kossti.sh        # store the script as executable
git commit -m "Add VPS deployment"
git push
```

Then on the VPS: `cd /var/www/kossti-api && git pull`.

`.gitattributes` keeps `*.sh` files with Linux line endings even when committed from Windows.

### 4.2 Create `.env.production`

```bash
nano /var/www/kossti-api/.env.production
```

```env
GO_ENV=production
PORT=8080

DB_HOST=postgres
DB_PORT=5432
DB_USER=kossti
DB_PASSWORD=LONG_RANDOM_PASSWORD
DB_NAME=kossti
DB_SSLMODE=disable

JWT_SECRET=SAME_AS_RAILWAY
S3_BUCKET=kossti
AWS_REGION=ap-southeast-1
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
OPENAI_API_KEY=...
```

- These are the **VPS** database values. Never put the Railway host or password here, or the VPS backend would keep using Railway.
- `DB_HOST=postgres` is the name of the database container. Containers find each other by service name.
- Write `NAME=value` with no spaces around `=` and no quotes.
- Generate passwords with `openssl rand -hex 32`.
- Do not set `DATABASE_URL`: the server prefers it over the `DB_*` values.

Protect and check the file:

```bash
cd /var/www/kossti-api
chmod 600 .env.production                         # only root can read it
sed -i 's/\r$//' .env.production                  # remove Windows line endings, if any
cat -A .env.production | grep DB_                 # lines must end in $ (not ^M$)
grep -E '^DB_' .env.production                    # shows the DB settings
```

Set a strong random DB password in one command (do this **before** the database is first started; Postgres keeps the first password):

```bash
sed -i "s/^DB_PASSWORD=.*/DB_PASSWORD=$(openssl rand -hex 32)/" .env.production
```

Use the same JWT secret as Railway, so logged-in users stay logged in:

```bash
sed -i 's/^JWT_SECRET=.*/JWT_SECRET=THE_RAILWAY_JWT_SECRET/' .env.production
grep -E '^(JWT_SECRET|DB_HOST|DB_USER|DB_NAME)=' .env.production   # DB_HOST=postgres, DB_USER=kossti, DB_NAME=kossti
```

### 4.3 Let Docker Compose read the env file automatically

```bash
cd /var/www/kossti-api
ls -la .env .env.production                     # does the shortcut exist?
ln -s .env.production .env                      # create it (use ln -sf to replace an old one)
ls -la .env                                     # shows: .env -> .env.production
docker compose -f docker-compose.prod.yml config | grep POSTGRES_
```

- `ln -s` creates a shortcut called `.env` that points to `.env.production`.
- `config` prints the final configuration. It must show `POSTGRES_USER: kossti` and no `variable is not set` warnings.

### 4.4 Start the database

```bash
docker compose -f docker-compose.prod.yml up -d postgres
docker compose -f docker-compose.prod.yml ps
```

Repeat `ps` until STATUS shows **(healthy)**. Commands run before that fail with a `socket ... No such file` error.

If it shows `Exited` or `Restarting`, or `service "postgres" is not running`:

```bash
docker compose -f docker-compose.prod.yml ps -a                      # -a also lists stopped containers
docker compose -f docker-compose.prod.yml logs --tail=50 postgres    # why it stopped
```

If it was started once with wrong or blank settings and holds **no real data yet**, reset it and start again:

```bash
docker compose -f docker-compose.prod.yml down -v       # deletes the (empty) database volume
docker compose -f docker-compose.prod.yml up -d postgres
docker compose -f docker-compose.prod.yml ps            # wait for (healthy)
```

### 4.5 Copy all data from Railway (Railway is only read, not changed)

Get the URL from Railway: Postgres service → Variables → `DATABASE_PUBLIC_URL` → eye icon. Use the public URL, not `DATABASE_URL`, which only works inside Railway.

```bash
cd /var/www/kossti-api

# 1. keep the URL in a variable (single quotes!)
RAILWAY_URL='postgresql://postgres:RAILWAY_PASSWORD@switchyard.proxy.rlwy.net:PORT/railway?sslmode=require'
echo "$RAILWAY_URL"       # check: must show the full URL, no placeholders
rm -f kossti.dump         # remove an old or empty dump file

# 2. test the connection: prints the product count on Railway
docker run --rm postgres:17 psql "$RAILWAY_URL" -c "select count(*) from products;"

# 3. dump Railway into a file
docker run --rm -v "$PWD":/backup postgres:17 \
  pg_dump --dbname="$RAILWAY_URL" -Fc --no-owner --no-privileges -f /backup/kossti.dump
ls -lh kossti.dump        # must be several MB (was 7.5 MB), never 0

# 4. import the file into the VPS database
docker compose -f docker-compose.prod.yml exec -T postgres \
  pg_restore -U kossti -d kossti --no-owner --no-privileges < kossti.dump

# 5. check
docker compose -f docker-compose.prod.yml exec postgres psql -U kossti -d kossti -c "select count(*) from products;"
```

Result on 2026-12-13: 2,255 products, 28 tables, all with data.

### 4.6 Check that every table was copied

```bash
cat > /tmp/count.sql <<'EOF'
select table_name,
  (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', table_schema, table_name), false, true, '')))[1]::text::int as rows
from information_schema.tables
where table_schema = 'public' and table_type = 'BASE TABLE'
order by 1;
EOF

docker run --rm -i postgres:17 psql "$RAILWAY_URL" -At -F ' ' < /tmp/count.sql > /tmp/railway.txt
docker compose -f docker-compose.prod.yml exec -T postgres psql -U kossti -d kossti -At -F ' ' < /tmp/count.sql > /tmp/vps.txt
diff /tmp/railway.txt /tmp/vps.txt && echo "ALL TABLES MATCH"
```

This counts the rows of every table on both sides and compares them. Small differences in `refresh_tokens` are normal, because people kept logging in on Railway.

Row counts on the VPS after the copy:

| Table | Rows | Table | Rows |
|---|---|---|---|
| products | 2255 | specifications | 85713 |
| product_translations | 2158 | specification_translations | 78500 |
| product_reviews | 1158 | specification_keys | 719 |
| product_review_translations | 1060 | specification_key_translations | 640 |
| images | 8759 | brands | 654 |
| categories | 136 | brand_translations | 575 |
| category_translations | 132 | brand_category | 1284 |
| comments | 24 | contacts | 25 |
| users | 9 | refresh_tokens | 182 |
| form_generator | 9 | feedback | 3 |

Images are not in the database; they are on S3 and keep working with the same AWS keys.

To see the VPS table list on screen: `cat /tmp/vps.txt`

### 4.7 Use port 8090 for the API (8080 was taken)

Starting the API failed with `failed to bind host port 127.0.0.1:8080/tcp: address already in use`. Finding out who uses the port:

```bash
ss -ltnp | grep ':8080'        # showed a Java program (pid 1040), not Kossti
ss -ltnp | grep ':8090'        # prints nothing = 8090 is free
```

Because that program belongs to something else, Kossti was moved to host port 8090 (inside the container the server still uses 8080):

```bash
cd /var/www/kossti-api
sed -i 's/127\.0\.0\.1:8080:8080/127.0.0.1:8090:8080/' docker-compose.prod.yml
sed -i 's#http://127.0.0.1:8080/health#http://127.0.0.1:8090/health#' kossti.sh
grep -n 8090 docker-compose.prod.yml kossti.sh     # both files must show 8090
```

The files in this repository already use 8090; the `sed` lines are only needed on a copy made before that change.

If a port is ever blocked by an **old Kossti** program instead, stop that program rather than changing ports:

```bash
docker stop OLD_CONTAINER_NAME
docker update --restart=no OLD_CONTAINER_NAME   # so it does not come back after a reboot
kill PID                                        # if it is a normal process (PID from ss output)
```

### 4.8 Clean up

```bash
rm kossti.dump /tmp/railway.txt /tmp/vps.txt
unset RAILWAY_URL
```

---

## 5. Remaining setup

### 5.1 Start the backend API

```bash
cd /var/www/kossti-api
./kossti.sh start
./kossti.sh logs                     # wait for "Server ready", then Ctrl+C
curl http://127.0.0.1:8090/health    # {"status":"ok"}
```

The first start builds the Docker image from the Go code and takes a few minutes.

`./kossti.sh logs` keeps following the log, so the `curl` line runs only after you press Ctrl+C.

In the log, `warning: failed loading .env.production: no such file or directory` is **normal**: the file is not copied into the container; Docker passes its values in as environment variables instead (`env_file` in `docker-compose.prod.yml`). A good start ends with:

```
Database connection successful!
[STARTUP] ✅ Server ready and accepting connections on 0.0.0.0:8080
```

(8080 is the port inside the container; on the VPS it is reached at 127.0.0.1:8090.)

### 5.2 Point the frontend at the VPS backend

```bash
nano /var/www/kossti/.env            # set: API_URL=http://127.0.0.1:8090
pm2 restart kossti --update-env
pm2 save
```

`API_URL` is read on the server side, so no `npm run build` is needed. Open https://kossti.com and check that products load.

### 5.3 Make the frontend start after a reboot

```bash
pm2 startup        # if it prints a command, run that command
pm2 save
```

Without this, the frontend stays offline after every VPS reboot. Docker containers already restart by themselves (`restart: always`).

### 5.4 Automatic restart (watchdog) and daily backup

```bash
mkdir -p /root/backups
crontab -e
```

Add at the bottom:

```cron
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * /var/www/kossti-api/kossti.sh watchdog >> /var/log/kossti-watchdog.log 2>&1
30 3 * * *  /var/www/kossti-api/kossti.sh backup   >> /var/log/kossti-backup.log 2>&1
```

- Every 5 minutes the watchdog checks that the API and the frontend answer, and restarts whichever does not.
- Every night at 03:30 the database is backed up to `/root/backups` (kept 14 days). Copy backups off the server now and then.

Test both by hand once, and check that cron has them:

```bash
/var/www/kossti-api/kossti.sh status                                # API: ok, Frontend: up (HTTP 403)
/var/www/kossti-api/kossti.sh backup && ls -lh /root/backups        # first backup on 2026-12-13: 7.5 MB
/var/www/kossti-api/kossti.sh watchdog                              # prints nothing when all is up
crontab -l                                                          # lists the installed jobs
```

Copy a backup to the PC (PowerShell on the PC):

```powershell
scp root@YOUR_VPS_IP:/root/backups/kossti-2026-12-13-2009.dump C:\Backups\
```

### 5.5 Public API domain (for the Flutter app)

1. Hostinger DNS: add an A record `api` → VPS IP.
2. Create `/etc/nginx/sites-available/kossti-api`:

   ```nginx
   server {
       listen 80;
       server_name api.kossti.com;
       client_max_body_size 10M;

       location / {
           proxy_pass http://127.0.0.1:8090;
           proxy_http_version 1.1;
           proxy_set_header Host $host;
           proxy_set_header X-Real-IP $remote_addr;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto $scheme;
       }
   }
   ```

3. Enable it and add HTTPS:

   ```bash
   ln -s /etc/nginx/sites-available/kossti-api /etc/nginx/sites-enabled/
   nginx -t && systemctl reload nginx
   certbot --nginx -d api.kossti.com
   curl https://api.kossti.com/health
   ```

4. Change the Flutter app's base URL from the Railway URL to `https://api.kossti.com`.

### 5.6 Security to-do

- Change the Railway database password (Railway → Postgres → Variables → `POSTGRES_PASSWORD`, redeploy). It was shared in a chat. The data stays.
- Replace the weak JWT secret with `openssl rand -hex 32` in `.env.production`, then `./kossti.sh restart`. Everyone has to log in again once.
- Revoke the GitHub token that was stored in the git remote URL, and use an SSH deploy key instead.

### 5.7 Railway from now on

Railway keeps running with the old data. Once the frontend and Flutter app use the VPS, new data is saved **only on the VPS**. Running section 4.5 again would replace the VPS data with Railway's older data, so do not repeat it after go-live.

---

## 6. Command dictionary

### Docker Compose

| Command | Meaning |
|---|---|
| `docker compose -f docker-compose.prod.yml ...` | Run a Compose command using the production file. `-f` = which file. |
| `up -d` | Create and start the containers. `-d` = in the background. |
| `up -d postgres` | Start only the `postgres` service. |
| `up -d --build api` | Rebuild the API image from the current code, then start it. |
| `ps` / `ps -a` | List the containers and their status. `-a` also shows stopped ones. |
| `logs -f --tail=200 api` | Show the last 200 log lines and keep following. Ctrl+C to exit. |
| `restart api` | Restart one service. |
| `stop` | Stop containers, keep everything. |
| `down` | Stop and remove containers. Data in the volume is kept. |
| `down -v` | **Also deletes the database volume = all data.** Only for an empty, broken setup. |
| `exec postgres <cmd>` | Run a command inside the running `postgres` container. |
| `exec -T` | Same, without a terminal: needed when feeding a file with `<` or saving with `>`. |
| `config` | Print the final config with variables filled in; shows warnings if a variable is missing. |
| `--env-file .env.production` | Read variables from this file. Not needed while the `.env` shortcut exists. |

### Docker

| Command | Meaning |
|---|---|
| `docker run --rm postgres:17 <cmd>` | Start a temporary Postgres 17 container just to run one command (e.g. `pg_dump`), then delete it (`--rm`). |
| `-v "$PWD":/backup` | Make the current folder visible inside that container as `/backup`, so the dump file lands on the VPS. |
| `-i` | Pass input (`< file`) into the container. |
| `docker ps` | List all running containers on the server. |
| `docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}'` | Same, showing only name, image and ports. |
| `docker stop NAME` | Stop a container. |
| `docker update --restart=no NAME` | Stop a container from starting again after a reboot. |
| `docker image prune -f` | Delete old unused images to free disk space (done by `kossti.sh deploy`). |
| `docker builder prune -f` | Delete Docker build cache (deploy removes cache older than 7 days). |
| `docker system df` | Disk used by images, containers, volumes, build cache. |
| `docker stats --no-stream` | Memory and CPU per container, right now. |
| `docker inspect -f '{{.State.OOMKilled}}' NAME` | `true` = the container was killed for using too much memory. |
| `systemctl restart docker` | Restart the Docker service: **all** containers of all projects restart. |

### PostgreSQL tools

| Command | Meaning |
|---|---|
| `pg_dump --dbname="$URL" -Fc -f file.dump` | Export a whole database into one file. `-Fc` = compact custom format. |
| `--no-owner --no-privileges` | Do not copy Railway's user names and permissions; the VPS user `kossti` owns everything. |
| `pg_restore -U kossti -d kossti < file.dump` | Import a dump into the database `kossti` as user `kossti`. |
| `--clean --if-exists` | Drop existing tables first (for restoring a backup over existing data). |
| `pg_restore --list` | Show what is inside a backup file (also checks it is valid). |
| `--data-only --table=NAME` | Restore only the rows of one table. |
| `drop schema public cascade; create schema public;` | Empty the whole database (all tables) before a full restore. |
| `createdb` / `dropdb` | Create / delete a database. |
| `truncate table NAME cascade` | Delete all rows of a table and of tables that depend on it. |
| `psql -U kossti -d kossti` | Open an SQL shell. `-c "..."` runs one query and exits. |
| `-At -F ' '` | Plain output with no headers, columns separated by a space (good for comparing). |

### PM2 (frontend)

| Command | Meaning |
|---|---|
| `pm2 list` | Show running Node apps. |
| `pm2 restart kossti --update-env` | Restart the frontend and reload its environment variables. |
| `pm2 logs kossti --lines 100` | Show frontend logs. |
| `pm2 show kossti` | Details, including the folder it runs from. |
| `pm2 restart all` | Restart every PM2 app on the server. |
| `pm2 save` | Remember the current list so it comes back after reboot. |
| `pm2 startup` | Make PM2 start when the server boots. |

### Shell

| Command | Meaning |
|---|---|
| `cd /var/www/kossti-api` | Go to that folder. |
| `ls -la` / `ls -lh file` | List files, including hidden ones / show file size. |
| `nano file` | Edit a file. Save: Ctrl+O, Enter. Exit: Ctrl+X. |
| `ln -s target link` | Create a shortcut `link` pointing to `target`. |
| `VAR='value'` / `"$VAR"` / `unset VAR` | Store a value in a variable / use it / remove it. Lost when the terminal closes. |
| `grep -E '^DB_' file` | Show lines that start with `DB_`. |
| `sed -i 's/\r$//' file` | Remove Windows line endings from a file. |
| `chmod +x file` | Allow running a script. |
| `curl http://127.0.0.1:8090/health` | Request a URL from the server itself. |
| `cmd > file` / `cmd < file` | Save output into a file / feed a file as input. |
| `diff a b` | Show the differences between two files; prints nothing if they are equal. |
| `cmd1 && cmd2` | Run `cmd2` only if `cmd1` succeeded. |
| `cmd1 \| cmd2` | Send the output of `cmd1` into `cmd2` (e.g. `... \| grep 8090`). |
| `cat file` / `cat -A file` | Show a file / show it with hidden characters (`^M` = Windows line ending). |
| `echo "$VAR"` | Print a variable, to check it is set. |
| `rm file` / `rm -f file` | Delete a file / delete it without an error if it does not exist. |
| `chmod 600 file` | Only the owner (root) can read and write the file. |
| `openssl rand -hex 32` | Generate a random 64-character password. |
| `ss -ltnp` | List every listening port and the program using it. |
| `kill PID` | Stop a process by its process id. |
| `free -h` / `df -h` | Memory use / disk use. |
| `swapon --show` | Show swap (empty = none). |
| `uptime` / `last -x reboot` | How long the VPS is up / when it rebooted. |
| `journalctl -k \| grep -i oom` | Out-of-memory kills in the kernel log. |
| `journalctl -u docker --since "1 day ago"` | Docker service log. |
| `timeout 30 CMD` | Stop CMD if it takes longer than 30 seconds. |
| `ssh root@IP` | Log in to the VPS. |
| `scp files root@IP:/path/` | Copy files from the PC to the VPS. Run on the **PC**. |
| `scp root@IP:/path/file C:\folder\` | Copy a file from the VPS to the PC. Run on the **PC**. |
| `curl -4 ifconfig.me` | Show the public IP of the machine you are on. |
| `cat > file <<'X'` ... `X` | Write the lines between the two markers into a file (heredoc). |
| `crontab -l` | List scheduled jobs. |
| `certbot --nginx -d DOMAIN` | Get a free HTTPS certificate and add it to Nginx. |
| `systemctl status nginx` / `systemctl restart nginx` | Check / restart Nginx. |

### Git

| Command | Meaning |
|---|---|
| `git clone URL folder` | Download a repository into a folder. |
| `git pull` | Get the newest code. |
| `git remote -v` / `git remote set-url origin URL` | Show / change where the code is pushed to. |
| `git add files` / `git add --chmod=+x file` | Mark files for the next commit / also mark a script as executable. |
| `git commit -m "message"` / `git push` | Save a commit / upload it to GitHub. |
| `crontab -e` | Edit scheduled jobs. |
| `nginx -t` / `systemctl reload nginx` | Test the Nginx config / apply it without downtime. |

---

## 7. Problems we hit and their fixes

| Error | Cause | Fix |
|---|---|---|
| `Process or Namespace kossti-client not found` | The PM2 name is `kossti`. | `pm2 list` shows the real name. |
| `compose file ... docker-compose.prod.yml: no such file` | File was only on the PC, not in git yet. | Copy with `scp` or commit, push and `git pull`. |
| `The "DB_USER" variable is not set` | Compose did not read `.env.production`. | `ln -s .env.production .env` (or add `--env-file .env.production`). |
| `service "postgres" is not running` | Container was started with blank settings and stopped. | Fix the env file, `down -v` (only while empty), `up -d postgres`. |
| `pg_dump: connection to server on socket "/var/run/postgresql..."` | pg_dump got no URL (variable empty or placeholder left in). | `echo "$RAILWAY_URL"`, set it again with single quotes, use `--dbname=`. |
| `psql: connection to server on socket ...` right after start | Postgres was still starting. | Wait for `(healthy)` in `ps`. |
| `pg_restore: input file is too short (read 0, expected 5)` | The dump file was empty because pg_dump had failed. | Redo the dump; check `ls -lh` shows MB. |
| `relation "products" does not exist` | The import step was skipped. | Run `pg_restore` (section 4.5 step 4). |
| Status showed `Frontend: curl: (22) ... error: 403` / `DOWN` | The frontend's middleware blocks the `curl` User-Agent with 403, so the old check thought it was down (and the watchdog would have restarted it every 5 minutes). | `kossti.sh` now counts any HTTP answer below 500 as up. Copy the new `kossti.sh` to the VPS. |
| `cd: I:GOkosstigocrit_server: No such file` / `Could not resolve hostname your_vps_ip` | A PowerShell (PC) command was run in the VPS terminal, with the IP placeholder still in it. | Run `scp` on the PC with the real IP, or write the file on the VPS with a heredoc (section 4.1). |
| `/usr/bin/env: 'bash\r'` | Windows line endings in `kossti.sh`. | `sed -i 's/\r$//' kossti.sh` |
| `./kossti.sh list-backups` only prints the usage line | The VPS still had the old `kossti.sh`. | Copy the new one (`scp` from the PC), `sed -i 's/\r$//' kossti.sh && chmod +x kossti.sh`, check with `./kossti.sh help`. |
| Watchdog log: `curl: (22) ... 403` + `Frontend down, restarting` | Old watchdog treated the frontend's 403 as down (once, 2026-12-13 20:10). | Fixed in the new `kossti.sh`. `pm2 describe kossti`: uptime grows, `unstable restarts 0`. |
| `rm: cannot remove '/root/.ssh/github_actions': No such file` | Private key already deleted or never created. | Section 8, step 5 (check commands). |
| `bash: cd: I:GOkosstigocrit_server` / `Remove-Item: command not found` on the PC | PowerShell commands typed into **Git Bash**. | Section 9: Git Bash uses `/i/GO/kossti/...` and `rm`. |
| `git push` but no GitHub Action ran | Nothing was committed. | `git commit` first, then `git push` (section 8, step 7). |
| Action fails: `usage: ssh [-46AaCf...` exit code 255 | Secrets missing in **that** repo (`SSH_HOST`/`SSH_USER` empty). | Add the 4 secrets in that repo (section 8, step 5), re-run. |
| Site down repeatedly, had to `systemctl restart docker` | Unknown yet: RAM, disk, or Docker hanging (shared VPS). | Run `./kossti.sh doctor` right after it happens, then section 2A. The watchdog now restarts a hanging Docker by itself. |
| `failed to bind host port 127.0.0.1:8080/tcp: address already in use` | Port 8080 is used by another program on the VPS (a Java process). | Kossti uses host port **8090** instead. Check a port with `ss -ltnp \| grep ':8090'`. |

Never run `docker compose down -v` once the database holds real data.

---

## 8. GitHub Actions: automatic deploy

### How it works

```
git push to main ──► GitHub Actions ──SSH (restricted key)──► VPS: kossti.sh ci
                                                                  ├─ deploy-api  → ./kossti.sh deploy
                                                                  └─ deploy-web  → ./kossti.sh deploy-web
```

| Repo | Workflow file | On push to `main` |
|---|---|---|
| `monijaman/gocrit_server` (backend) | `.github/workflows/deploy.yml` | 1. builds the Go code on GitHub (stops here if it does not compile) 2. SSH → `deploy-api` |
| `monijaman/Kossti-Client` (frontend, local folder `crit_client`) | `.github/workflows/deploy.yml` | SSH → `deploy-web` |

What the VPS does:

| `./kossti.sh deploy` (backend) | `./kossti.sh deploy-web` (frontend) |
|---|---|
| `git fetch` + `git checkout -f -B main origin/main` (server = GitHub main exactly) | same, in `/var/www/kossti` |
| database backup | `npm ci` |
| `docker compose up -d --build api` | `npm run build` |
| waits until the container is **healthy** (max 150 s) | `pm2 restart kossti` + `pm2 save` |
| fails (red ❌ on GitHub, with the API log) if not healthy | fails if the site does not answer |

While a deploy runs, the watchdog does nothing (lock file `/tmp/kossti-maintenance.lock`).

**Safety:** the GitHub key can **only** run `deploy-api`, `deploy-web` or `status` on the VPS: `authorized_keys` forces every login with it into `kossti.sh ci`, which refuses everything else. A leaked key cannot open a shell or touch the other projects on the VPS. The VPS identity is pinned in `SSH_KNOWN_HOSTS`, so GitHub only talks to the real server.

**Rule:** do not edit code on the VPS. Every deploy replaces it with GitHub `main`. `.env.production`, `.env`, `uploads/` and `node_modules` are not in git and are kept.

### One-time setup

#### Step 1: The VPS must have the new `kossti.sh` (with `ci`, `deploy-web`)

PowerShell on the PC:

```powershell
cd I:\GO\kossti\gocrit_server
scp kossti.sh root@VPS_IP:/var/www/kossti-api/
```

VPS:

```bash
cd /var/www/kossti-api
sed -i 's/\r$//' kossti.sh && chmod +x kossti.sh
./kossti.sh                  # usage line must list deploy-web
```

#### Step 2: The VPS must be able to download both repos from GitHub

```bash
git -C /var/www/kossti-api remote -v
git -C /var/www/kossti remote -v
git -C /var/www/kossti-api fetch origin main
git -C /var/www/kossti fetch origin main
```

- Both `fetch` commands work → go to step 3. (Checked 2026-12-14: both repos are **public**, the VPS remotes are plain `https://github.com/...` URLs without a token, so no deploy keys are needed.)
- A URL contains a token (`https://user:ghp_...@github.com/...`) → remove it (revoke the token on GitHub too), and use deploy keys as below.
- `fetch` asks for a password or says `Repository not found` → the repo is private; use deploy keys:

```bash
# one read-only key per repo (GitHub allows a deploy key on one repo only)
ssh-keygen -t ed25519 -f /root/.ssh/deploy_backend  -N "" -C "vps-pull-gocrit_server"
ssh-keygen -t ed25519 -f /root/.ssh/deploy_frontend -N "" -C "vps-pull-Kossti-Client"
cat /root/.ssh/deploy_backend.pub    # → GitHub gocrit_server → Settings → Deploy keys → Add (read-only)
cat /root/.ssh/deploy_frontend.pub   # → GitHub Kossti-Client → Settings → Deploy keys → Add (read-only)

cat >> /root/.ssh/config <<'EOF'
Host github-backend
  HostName github.com
  User git
  IdentityFile /root/.ssh/deploy_backend
  IdentitiesOnly yes
Host github-frontend
  HostName github.com
  User git
  IdentityFile /root/.ssh/deploy_frontend
  IdentitiesOnly yes
EOF
chmod 600 /root/.ssh/config

git -C /var/www/kossti-api remote set-url origin git@github-backend:monijaman/gocrit_server.git
git -C /var/www/kossti     remote set-url origin git@github-frontend:monijaman/Kossti-Client.git
ssh -T git@github-backend            # answer "yes" once; says "successfully authenticated"
ssh -T git@github-frontend
git -C /var/www/kossti-api fetch origin main
git -C /var/www/kossti fetch origin main
```

#### Step 3: Create the restricted key for GitHub Actions (on the VPS)

```bash
ssh-keygen -t ed25519 -f /root/.ssh/github_actions -N "" -C "github-actions-kossti"

# allow it to log in, but ONLY into "kossti.sh ci"
echo "command=\"/var/www/kossti-api/kossti.sh ci\",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty $(cat /root/.ssh/github_actions.pub)" >> /root/.ssh/authorized_keys

# test it
ssh -i /root/.ssh/github_actions -o StrictHostKeyChecking=accept-new root@localhost status   # shows the status
ssh -i /root/.ssh/github_actions root@localhost ls                                          # "Not allowed: 'ls'"
```

#### Step 4: Collect the values for the GitHub secrets (on the VPS)

```bash
curl -4 -s ifconfig.me; echo                                # → SSH_HOST (the VPS IP)
ssh-keyscan -t ed25519,ecdsa,rsa $(curl -4 -s ifconfig.me)  # → SSH_KNOWN_HOSTS (all lines)
cat /root/.ssh/github_actions                                # → SSH_PRIVATE_KEY (all lines, incl. BEGIN/END)
```

**About the `ssh-keyscan` output.** It prints lines like:

```
# 1.2.3.4:22 SSH-2.0-OpenSSH_10.2p1 Ubuntu-2ubuntu3.8      ← comment, not needed
1.2.3.4 ssh-rsa AAAAB3NzaC1yc2E...(very long)...
1.2.3.4 ecdsa-sha2-nistp256 AAAAE2VjZHNh...
1.2.3.4 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5...
```

- Copy the lines **without** `#`. Each must have 3 parts: IP, type, long key. The `ssh-rsa` line is about 550 characters and wraps over several screen rows; copy it completely.
- These are the server's **public** identity, not a secret password.
- Print only the needed lines: `ssh-keyscan -t ed25519,ecdsa,rsa VPS_IP 2>/dev/null | grep -v '^#'`
- If copying from the terminal breaks the lines, save them on the PC and copy from Notepad (Git Bash on the PC):

  ```bash
  ssh root@VPS_IP "ssh-keyscan -t ed25519,ecdsa,rsa VPS_IP 2>/dev/null | grep -v '^#'" > ~/known_hosts.txt
  notepad ~/known_hosts.txt
  ```

**Copying the private key.** Select from `-----BEGIN OPENSSH PRIVATE KEY-----` to `-----END OPENSSH PRIVATE KEY-----` (both lines included) and copy:

| Terminal | Copy |
|---|---|
| Windows Terminal / PowerShell / VS Code terminal | `Ctrl+Shift+C` or right-click → Copy |
| Git Bash (MinTTY) | selecting copies, or `Ctrl+Insert` |
| PuTTY | selecting copies |

`Ctrl+C` alone in a terminal does **not** copy (it cancels). If the copy breaks, use Notepad and delete the file afterwards (Git Bash on the PC):

```bash
scp root@VPS_IP:/root/.ssh/github_actions ~/github_actions_key
notepad ~/github_actions_key
rm ~/github_actions_key
```

Never put the private key into a git repository or any project file. It belongs only in the GitHub secret.

#### Step 5: Add the secrets in **both** repos

GitHub → repo → **Settings** (last tab, ⚙️) → left menu **Security → Secrets and variables → Actions** → **Secrets** tab → **New repository secret** → Name + Secret → **Add secret**.

- https://github.com/monijaman/gocrit_server/settings/secrets/actions
- https://github.com/monijaman/Kossti-Client/settings/secrets/actions

Do it in **both** repos. Secrets are per repo: the backend cannot use the frontend's secrets. In `Kossti-Client` some already existed from the old workflow: click ✏️ **Update** and paste the new value.

| Secret | Value |
|---|---|
| `SSH_HOST` | VPS IP from step 4 |
| `SSH_USER` | `root` |
| `SSH_PRIVATE_KEY` | the whole private key from step 4 |
| `SSH_KNOWN_HOSTS` | the `ssh-keyscan` lines from step 4 |

Both repos must then list the same 4 names: `SSH_HOST`, `SSH_KNOWN_HOSTS`, `SSH_PRIVATE_KEY`, `SSH_USER`. GitHub never shows the values again; that is normal.

Common mistakes: added under **Variables** (not Secrets), under **Dependabot/Codespaces** (not Actions), a typo or trailing space in the name, private key copied without the BEGIN/END lines.

Then delete the private key from the VPS (GitHub has it now; the `.pub` and the `authorized_keys` line stay):

```bash
rm /root/.ssh/github_actions
```

`rm: cannot remove ... No such file or directory` means it was already deleted (or never created). Check:

```bash
ls -la /root/.ssh/                                  # github_actions.pub must exist
grep -c 'kossti.sh ci' /root/.ssh/authorized_keys   # must print 1
```

If `github_actions.pub` is missing or the count is 0, the key was never created: redo step 3. If you lost the private key before saving it in GitHub, make a new one (step 3), update `SSH_PRIVATE_KEY` in **both** repos, and delete the old `kossti.sh ci` line from `authorized_keys`.

#### Step 6: Remove the old frontend deploy key

The old `Kossti-Client` workflow used a key with **full** root access. Find its line in `authorized_keys` (the old one has no `command=` in front) and delete only that line. Do not delete your own login key (the one from your PC).

```bash
cp /root/.ssh/authorized_keys /root/.ssh/authorized_keys.bak   # backup first
cat -n /root/.ssh/authorized_keys                              # numbered list, one key per line
nano /root/.ssh/authorized_keys                                # delete the old line, Ctrl+O Enter, Ctrl+X
```

Keep: the line starting with `command="/var/www/kossti-api/kossti.sh ci"` and your own login key. Not sure? Do not delete; restore with `cp /root/.ssh/authorized_keys.bak /root/.ssh/authorized_keys`.

#### Step 7: Push the workflows (what was actually done)

Git Bash on the PC, backend. **Commit, then push.** Pushing without a new commit sends nothing and no workflow starts:

```bash
cd /i/GO/kossti/gocrit_server
git status                               # files to commit
git add .github/workflows/deploy.yml kossti.sh docker-compose.prod.yml Readme/VPS_DEPLOYMENT.md
git add --chmod=+x kossti.sh
git commit -m "Add GitHub Actions deploy to VPS"
git push origin main                     # must end with a line like: 0305023..abc1234  main -> main
git log --oneline -1 origin/main         # check: GitHub has your newest commit
```

Frontend: the workflow runs from `main`, local work is on `develop`, and `develop` had commits that were not ready for `main`. So only the workflow commit was copied to `main` with `cherry-pick` (instead of merging all of `develop`):

```bash
cd /i/GO/kossti/crit_client
git stash push readme/README.md          # set aside an unrelated, unfinished edit
git add .github/workflows/deploy.yml
git commit -m "Deploy via restricted VPS key"
git push origin develop

git checkout main
git pull origin main
git cherry-pick develop                  # copies only the newest develop commit to main
git push origin main                     # starts the frontend deploy

git checkout develop
git stash pop                            # bring the edit back
```

Watch it: GitHub → repo → **Actions** → the newest run. Green ✅ = deployed.

- https://github.com/monijaman/gocrit_server/actions → log ends with `Backend deploy OK`
- https://github.com/monijaman/Kossti-Client/actions → log ends with `Frontend deploy OK`

No run appears after a push? Check that the commit really reached GitHub (`git log --oneline -1 origin/main`), and that Actions are enabled: repo → **Settings → Actions → General → Allow all actions and reusable workflows**.

#### Step 8: Check that everything works

```bash
# VPS
cd /var/www/kossti-api
git log -1 --oneline                                     # same commit as on GitHub
./kossti.sh list-backups                                 # a new backup from the deploy
./kossti.sh status                                       # API ok, Frontend up (HTTP 403)
grep -c 'kossti.sh ci' /root/.ssh/authorized_keys        # 1
```

On GitHub: both repos list the 4 secrets; Actions → **Run workflow** (deploy without a code change) → green ✅.

### Daily use

| Task | How |
|---|---|
| Deploy backend | push to `main` of `gocrit_server` |
| Deploy frontend | push/merge to `main` of `Kossti-Client` |
| Deploy again without a code change | GitHub → Actions → workflow → **Run workflow** |
| Deploy by hand on the VPS | `./kossti.sh deploy` / `./kossti.sh deploy-web` |
| Go back to an older version | on the PC: `git revert <commit>` and push (the deploy then runs the old code) |

### When a deploy fails (red ❌)

Open the failed run in the Actions tab and read the last lines of the **Deploy** step.

| Message | Cause | Fix |
|---|---|---|
| `Build the API` step failed | Go code does not compile. Nothing was deployed; the site still runs the old version. | Fix the code, push again. |
| `Secret SSH_... is missing or empty` (step **Check secrets**), or ssh prints `usage: ssh [-46AaCf...` with exit code 255 | That secret is not set **in this repo**. Secrets are per repo: the frontend repo having them does not help the backend. | Add the 4 secrets in this repo (section 8, step 5). Names must be exact, under **Actions** secrets (not Variables). Then Actions → failed run → **Re-run all jobs**. |
| `Host key verification failed` | `SSH_KNOWN_HOSTS` wrong/empty/cut off, or the VPS was reinstalled. | Redo step 4 (copy complete lines, without `#` lines) → update the secret. |
| No run appears after `git push` | No new commit was pushed (files were staged but `git commit` was skipped), or Actions are disabled. | `git status`, `git commit`, `git push`; check `git log -1 origin/main`. Settings → Actions → General → allow actions. |
| `Permission denied (publickey)` / `error in libcrypto` | `SSH_PRIVATE_KEY` wrong or cut off (BEGIN/END lines missing), or the `authorized_keys` line is missing. | Redo steps 3–5. |
| `Not allowed: '...'` | Workflow sends a word other than `deploy-api`/`deploy-web`/`status`. | Check the last line of the workflow file. |
| `ERROR: API is not healthy after deploy` | New code starts but crashes (log lines are printed). The database was backed up just before. | Fix and push. Quick undo: `git revert` the commit and push. |
| `ERROR: frontend does not answer` | Next.js crashed after build. | Check `pm2 logs kossti`; fix and push, or revert. |
| `fatal: could not read Username` / `Repository not found` (during git fetch) | VPS cannot download the repo. | Step 2 (deploy keys). |
| `npm ci` error about package-lock | `package-lock.json` does not match `package.json`. | On the PC: `npm install`, commit `package-lock.json`, push. |

---

## 9. GitHub token cleanup, Git Bash vs PowerShell

### Where the token was (found 2026-12-13)

A GitHub personal access token (`ghp_...`) was stored in plain text in two places on the PC:

| Place | What it was |
|---|---|
| `I:\GO\kossti\gocrit_server\.git\config` | remote URL `https://monijaman:ghp_...@github.com/monijaman/gocrit_server.git` |
| `C:\Users\User\.git-credentials` | saved by `credential.helper=store` (plain-text file) |

The VPS was clean (plain `https://github.com/...` remotes, no `/root/.git-credentials`).

### What was done

1. **Revoke on GitHub** (makes the token useless everywhere): github.com → avatar → **Settings → Developer settings → Personal access tokens** → check **Tokens (classic)** and **Fine-grained tokens** → delete it.
2. **PC, Git Bash:**

   ```bash
   cd /i/GO/kossti/gocrit_server
   git remote set-url origin https://github.com/monijaman/gocrit_server.git
   git remote -v                                   # no ghp_ in the URL
   git config --global credential.helper manager   # Windows Credential Manager instead of a plain-text file
   rm ~/.git-credentials                           # delete the plain-text token file
   ```

   The next `git push` opens a browser to log in; Windows stores the login securely.
3. **VPS check:**

   ```bash
   git -C /var/www/kossti-api remote -v
   git -C /var/www/kossti remote -v
   ls -la /root/.git-credentials      # "No such file" = good
   ```

### Check it is clean

```bash
# PC, Git Bash
ls ~/.git-credentials                       # No such file or directory
git config --global credential.helper       # manager
git -C /i/GO/kossti/gocrit_server remote -v # no ghp_
grep -l "ghp_" /i/GO/kossti/*/.git/config   # prints nothing
```

### Repos

| Local folder | GitHub repo | Note |
|---|---|---|
| `I:\GO\kossti\gocrit_server` | `monijaman/gocrit_server` | public |
| `I:\GO\kossti\crit_client` | `monijaman/Kossti-Client` | public; was renamed from `crit_client`, GitHub forwards the old name (same commits) |

Optional, make the PC use the new name: `git -C /i/GO/kossti/crit_client remote set-url origin https://github.com/monijaman/Kossti-Client.git`

Both repos are **public**: never commit `.env`, keys, passwords or tokens. This README contains only placeholders.

### Git Bash vs PowerShell vs VPS

Three different terminals, three different syntaxes:

| | Git Bash (PC) | PowerShell (PC) | VPS (after `ssh root@VPS_IP`) |
|---|---|---|---|
| Prompt looks like | `User@PC MINGW64 /i/GO/kossti` | `PS I:\GO\kossti>` | `root@vmiXXXXXXX:~#` |
| Project folder | `cd /i/GO/kossti/gocrit_server` | `cd I:\GO\kossti\gocrit_server` | `cd /var/www/kossti-api` |
| Delete a file | `rm file` | `Remove-Item file` | `rm file` |
| Home folder | `~` = `C:\Users\User` | `$HOME` | `~` = `/root` |
| `scp` to the VPS | yes | yes | no (you are already on the VPS) |

- `bash: cd: I:GOkosstigocrit_server` = a PowerShell path typed into Git Bash (bash eats the `\`).
- `Remove-Item: command not found` = a PowerShell command typed into Git Bash.
- `ssh: Could not resolve hostname your_vps_ip` = the placeholder `VPS_IP` was not replaced, or the command was run on the VPS instead of the PC.
- Find the VPS IP: run `curl -4 ifconfig.me` on the VPS.

