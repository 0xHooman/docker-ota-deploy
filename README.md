# docker-ota-deploy

[![CI](https://github.com/0xHooman/docker-ota-deploy/actions/workflows/ci.yml/badge.svg)](https://github.com/0xHooman/docker-ota-deploy/actions/workflows/ci.yml)
![Bash](https://img.shields.io/badge/bash-4EAA25?logo=gnubash&logoColor=white) ![Docker](https://img.shields.io/badge/Docker-2496ED?logo=docker&logoColor=white)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

Deploy a single-page app's static build **into a running nginx container** in seconds, without rebuilding the image or restarting anything. Every deploy keeps an image snapshot so you can roll back.

It was extracted from the deploy routine of a production CRM that ships frontend fixes several times a day.

## What it protects against

Each guard exists because the failure behind it happened at least once:

| Guard | The failure it prevents |
|---|---|
| **Refuses when there are uncommitted changes** (override: `ALLOW_DIRTY=1`) | The build uses committed code only, so deploying would silently remove someone's live but uncommitted work from production |
| **Clean build from `git archive HEAD`** in a throwaway container | Stray local files ending up in the bundle; "works on my machine" builds |
| **Bundle sanity check** (`BUNDLE_MUST_CONTAIN`) | A bundle built without its production env, with the API base falling back to `localhost` so every browser fails to connect |
| **`docker commit` after `docker cp`** | `docker cp` changes only the container. A reboot or `compose up --force-recreate` brings back the last *built* image and quietly undoes weeks of deploys. |
| **Rollback image snapshot before any change** | Being unable to undo a bad deploy quickly |
| **Keeps only the last N rollback images** | Snapshots filling the disk |
| **Health check on exit** | Finding out from users |

## Use

```bash
cp deploy.env.example deploy.env    # set APP_DIR, WEB_CONTAINER, health URLs...
./deploy.sh                          # build, check, deploy, snapshot, health-check
./rollback.sh                        # list snapshots
./rollback.sh myapp-web:rollback-20260101-120000
```

Exit codes: `0` deployed and healthy, `1` refused before changing anything, `2` deployed but the health check failed (the rollback command is printed).

## Requirements

Bash, Docker and git on the host. The frontend can use any build tool that writes an `index.html`; the defaults assume Vite.

## Licence

MIT
