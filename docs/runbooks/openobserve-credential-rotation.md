# OpenObserve root password change (IFRNLLEI01PRD-1082)

## Status
- **De-hardcode: DONE (2026-06-16).** No OpenObserve credential is in source.
  `scripts/export-otel-traces.py` and `scripts/lib/obs_log.py` build their login from
  `OPENOBSERVE_USER` + `OPENOBSERVE_TOKEN` in the gitignored `.env`.
- **Changed: 12 December 2026**, with the procedure below. The value lives in `.env`
  (`OPENOBSERVE_TOKEN`), in OpenBao `secret/claude-gateway/env` (copied hourly by
  `scripts/sync-local-secrets-to-openbao.py`), and in the compose file on the host.

## Facts that matter
- Host: nlopenobserve01 (LXC VMID_REDACTED on nl-pve03), `/srv/openobserve/docker-compose.yml`,
  container `openobserve`. The root password is set inline there as `ZO_ROOT_USER_PASSWORD`
  (file mode 0600).
- Users: the root account plus two admin accounts with their own logins (`tg shipper`,
  `Territory Grounder`). Admins cannot reset root. OpenObserve OSS refuses to create a
  second root user (`POST /api/default/users` → 400).
- Password rules: 8-128 characters with a lowercase letter, an uppercase letter, a digit
  and a special character. Use only `-_.+` as specials: `$` is read as a variable by
  docker compose, `#` starts a comment in `.env`.
- ⚠ After an API password change the **web login** switches at once, but **API Basic auth
  keeps accepting the old password and refusing the new one until the container is
  recreated** (an in-memory copy). The ingest scripts use Basic auth, so step 5 is required.
- It is not known whether OpenObserve re-applies `ZO_ROOT_USER_PASSWORD` to an existing root
  at boot. Keep the compose value equal to the live password so it makes no difference.

## Procedure (~10 min, a few seconds of ingest gap at step 5)
1. **Back up the user database** on the host (online, safe while running):
   ```
   umask 077; python3 -c "import sqlite3; s=sqlite3.connect('file:/srv/openobserve/data/openobserve/db/metadata.sqlite?mode=ro', uri=True); d=sqlite3.connect('/root/openobserve-metadata-before-pw-change.sqlite'); s.backup(d)"
   ```
2. **Change the password through the API** while the old one still works, from
   nl-claude01: `PUT http://10.0.181.X:5080/api/default/users/<root email>` with Basic
   auth (old password) and body `{"change_password": true, "old_password": "<old>",
   "new_password": "<new>"}` → `200 User updated successfully`. Send it from a script, never
   on a command line.
3. **Check the web login**: `POST /auth/login {"name": "<root email>", "password": "<new>"}`
   → `{"status": true}`; the old password → 401.
4. **Update `.env`** `OPENOBSERVE_TOKEN` on nl-claude01, then run
   `scripts/sync-local-secrets-to-openbao.py` so OpenBao (and the GitHub mirror guard) know it.
5. **Update the compose file** on the host: `ZO_ROOT_USER_PASSWORD: "<new>"`, keep it 0600,
   then `docker compose up -d openobserve` (recreates the container; a plain `docker restart`
   keeps the old environment).
6. **Verify**: new password → `GET /api/default/users` 200 and web login true; old password →
   401 on both; `export-otel-traces.py` ingest 200; `obs_log.ship()` returns True.
7. Delete any leftover copy of the old compose file.

## Rollback (only if no working root password is left)
Stop the container, copy the step-1 backup over `/srv/openobserve/data/openobserve/db/metadata.sqlite`,
remove `metadata.sqlite-wal` and `metadata.sqlite-shm`, start it again. The old password works
again; repeat from step 2.
