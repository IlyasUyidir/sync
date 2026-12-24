.PHONY: help reset demo switch up e2e test test-core admin backup-key backup restore-test restore rotate-jwt psql logs secrets docker
.DEFAULT_GOAL := help

SECRETS := postgres_password authenticator_password sync_ops_password sync_backup_password jwt_secret

# P1.3: the site's name as Compose resolves it (the shell's SYNC_HOST, else .env's, else localhost), into $$h, so the
# messages and the tests use the name the stack was started with
SYNC_HOST_OF_COMPOSE = h=$$(docker compose config --format json | sed -n 's/.*"SYNC_HOST": *"\([^"]*\)".*/\1/p' | head -n 1); \
  [ -n "$$h" ] || { echo "SYNC_HOST could not be read from docker compose config"; exit 1; }

help:
	@echo "make reset   delete the local database and build it again with the june demo data (all its data is lost)"
	@echo "make demo    load a demo scenario into a fresh database (SCENARIO=june; CHECKPOINT=1 keeps it as sync_june_0)"
	@echo "make switch  start a demo scenario again in seconds: SCENARIO=june (steps 1 to 8) or SCENARIO=yearend (step 9)"
	@echo "make up      start the API and the app: https://localhost (rebuilds the app when web/ changed)"
	@echo "make e2e     run the end-to-end tests against the running stack (needs CHECKPOINT=1 once: make demo CHECKPOINT=1)"
	@echo "make test    run the database tests, on copies of the database (one file: make test FILE=c08; the jobs: FILE=jobs)"
	@echo "make test-core  run the core tests on a database of the core migrations only (C16-3)"
	@echo "make admin EMAIL=… NAME='…'  add the first sysadmin of a new installation (asks for a temporary password)"
	@echo "make backup-key     make the key backups are encrypted to, once; its private half goes to ~/sync-backup-key.txt (KEY=…)"
	@echo "make backup         back up now, into backups/ (every night by itself)"
	@echo "make restore-test   back up now and prove the backup restores (every week by itself)"
	@echo "make restore FILE=backups/….dump.age  put a backup in place of the database (KEY=… its private key, FORCE=1 over books in use)"
	@echo "make rotate-jwt     change the key that signs sessions (after a leak)"
	@echo "make psql    open the database as superuser"
	@echo "make logs    follow the database log"

# C14.1 (the scenario joins when it exists)
reset: docker secrets
	docker compose down --volumes --remove-orphans
	docker compose up --detach --build --wait db
	@$(MAKE) --no-print-directory demo
	@$(MAKE) --no-print-directory test

# C14.19: on a database that is still in live mode (a fresh `make reset` without it). P2.11: migrate runs first (a fresh
# volume has no tables yet; it is safe to run again). The API and the jobs are stopped meanwhile: a checkpoint copies
# `sync`, which nothing may be connected to then. If the loader fails, what was running runs again and make fails with its status.
ALONE = on=$$(docker compose ps --services --status running api jobs); \
  docker compose stop api jobs >/dev/null 2>&1 || true; \
  $(1) && exit 0; \
  status=$$?; [ -z "$$on" ] || docker compose start $$on >/dev/null 2>&1 || true; exit $$status
demo: docker secrets
	@docker compose up --detach --wait db
	@docker compose run --rm -T migrate
	@$(call ALONE,docker compose run --rm -T --entrypoint sh -e SYNC_CHECKPOINT=$(CHECKPOINT) migrate /db/demo/load.sh $(or $(SCENARIO),june))
	@$(MAKE) --no-print-directory up

# C14.20: only over demo data; what was done in it since it was loaded is lost
switch: docker secrets
	@[ -n "$(SCENARIO)" ] || { echo "Usage: make switch SCENARIO=june, or make switch SCENARIO=yearend"; exit 1; }
	@docker compose up --detach --wait db
	@$(call ALONE,docker compose run --rm -T --entrypoint sh migrate /db/demo/switch.sh $(SCENARIO))
	@$(MAKE) --no-print-directory up

# P2.11: api and jobs once the migrations ran, then web
up: docker secrets
	@docker compose up --detach --build --wait api web jobs
	@$(SYNC_HOST_OF_COMPOSE); echo "Sync is running: https://$$h"

# P4.3, P1: against the running stack; the identity tests use the checkpoint sync_june_0 (make demo CHECKPOINT=1)
e2e: up
	@$(SYNC_HOST_OF_COMPOSE); cd web && SYNC_HOST="$$h" SYNC_URL="https://$$h" SYNC_PSQL='docker compose -f ../compose.yaml exec -T db psql -U postgres' npx playwright test $(FILE)

test: docker secrets
	@sh scripts/trace.sh
	@docker compose --progress quiet up --detach --build --wait db
	@docker compose --progress quiet exec -T -e PGOPTIONS='-c client_min_messages=warning' db dropdb -U postgres --if-exists --force sync_test
	@docker compose --progress quiet run --rm -T -e PGDATABASE=sync_test migrate > /dev/null
	@[ "$(FILE)" = jobs ] || docker compose --progress quiet run --rm -T test $(FILE)
	@[ -n "$(filter-out jobs,$(FILE))" ] || { docker compose --progress quiet build test-jobs && docker compose --progress quiet run --rm -T test-jobs; }

# C16-3: core alone builds a working database
test-core: docker secrets
	@docker compose --progress quiet up --detach --build --wait db
	@docker compose --progress quiet exec -T -e PGOPTIONS='-c client_min_messages=warning' db dropdb -U postgres --if-exists --force sync_test
	@docker compose --progress quiet run --rm -T -e PGDATABASE=sync_test -e SYNC_CORE=1 migrate > /dev/null
	@docker compose --progress quiet run --rm -T -e SYNC_CORE=1 test $(FILE)

# C2.18: the password is typed without echo and reaches the container through the environment, never a command line
admin: docker secrets
	@[ -n "$(EMAIL)" ] && [ -n "$(NAME)" ] || { echo "Usage: make admin EMAIL=you@company.ma NAME='Your Name'"; exit 1; }
	@docker compose up --detach --wait db
	@printf 'Temporary password (12 to 72 characters): '; stty -echo; IFS= read -r pw; printf '\nAgain: '; IFS= read -r pw2; stty echo; echo; \
	  [ "$$pw" = "$$pw2" ] || { echo "The two passwords differ; nothing was changed"; exit 1; }; \
	  SYNC_ADMIN_EMAIL='$(EMAIL)' SYNC_ADMIN_NAME='$(NAME)' SYNC_ADMIN_PASSWORD="$$pw" \
	  docker compose run --rm -T --entrypoint sh -e SYNC_ADMIN_EMAIL -e SYNC_ADMIN_NAME -e SYNC_ADMIN_PASSWORD migrate /db/admin.sh

# P5.10: the private half is written once, to KEY, and goes nowhere else. The public file keeps its inode, which the containers hold.
backup-key: docker secrets
	@[ ! -s secrets/backup_age.pub ] || [ "$(FORCE)" = 1 ] || { \
	  echo "There is a backup key already. FORCE=1 makes another; backups written before still need the old one."; exit 1; }
	@key="$(or $(KEY),$$HOME/sync-backup-key.txt)"; [ ! -e "$$key" ] || { echo "$$key exists: nothing was changed"; exit 1; }; \
	  docker compose --progress quiet build jobs || exit 1; \
	  umask 077; docker compose --progress quiet run --rm -T --no-deps --entrypoint age-keygen jobs > "$$key"; \
	  pub=$$(sed -n 's/^# public key: //p' "$$key"); [ -n "$$pub" ] || { rm -f "$$key"; echo "No key was made"; exit 1; }; \
	  printf '%s\n' "$$pub" > secrets/backup_age.pub; \
	  echo "Private key: $$key"; echo "Move it to a USB key or a password manager, then delete it here: without it no backup opens."
	@docker compose up --detach --build --force-recreate --wait jobs
	@$(MAKE) --no-print-directory restore-test

# P5.7: SYNC_WAIT: behind the same job already under way
backup: docker secrets
	@docker compose up --detach --wait jobs
	@docker compose exec -T -e SYNC_WAIT=1 jobs sh /jobs/backup.sh

# P5.6: the private key is not here, so what is tested is a backup made now, before its dump is deleted
restore-test: docker secrets
	@docker compose up --detach --wait jobs
	@docker compose exec -T -e SYNC_WAIT=1 jobs sh /jobs/backup.sh test

# P5.2, P5.7, P5.10: migrate runs before (the roles) and after (the JWT key, migrations newer than the backup)
restore: docker secrets
	@[ -n "$(FILE)" ] && [ -f "$(FILE)" ] || { echo "Usage: make restore FILE=backups/….dump.age"; exit 1; }
	@docker compose up --detach --wait db
	@docker compose run --rm -T migrate
	@docker compose --progress quiet build restore
	@key="$(KEY)"; [ -n "$$key" ] || { printf 'File of the private key: '; IFS= read -r key; }; case "$$key" in "~/"*) key="$$HOME/$${key#??}" ;; esac; \
	  [ -f "$$key" ] || { echo "No such file: $$key"; exit 1; }; folder=$$(cd "$$(dirname "$(FILE)")" && pwd); \
	  $(call ALONE,docker compose run --rm -T -e FORCE=$(FORCE) -v "$$folder:/from:ro" restore "/from/$(notdir $(FILE))" < "$$key")
	@$(MAKE) --no-print-directory up

# C1.52: the database first, so a failure leaves both sides on the old key; the file is then replaced whole
rotate-jwt: docker secrets
	@docker compose up --detach --wait db
	@umask 077; new=$$(openssl rand -hex 32) && printf '%s' "$$new" > secrets/jwt_secret.new; \
	  docker compose run --rm -T --entrypoint sh migrate /db/rotate_jwt.sh < secrets/jwt_secret.new || { rm -f secrets/jwt_secret.new; exit 1; }; \
	  mv -f secrets/jwt_secret.new secrets/jwt_secret
	@docker compose up --detach --no-deps --force-recreate --wait api
	@echo "New key in place: open screens renew their session by themselves"

psql: docker secrets
	@docker compose up --detach --wait db
	@docker compose exec db psql -U postgres -d sync

logs: docker secrets
	@docker compose exec db sh -c 'tail -n 50 -F /var/log/sync/*.json'

# P2.4: each file is written once, without a final newline, and never replaced; an existing JWT secret must be one line
# of 64 or more hex characters (32 random bytes)
secrets:
	@umask 077; mkdir -p secrets; for s in $(SECRETS); do \
	  [ -s secrets/$$s ] || { v=$$(openssl rand -hex 32) && printf '%s' "$$v" > secrets/$$s; } || exit 1; \
	done; [ -e secrets/backup_age.pub ] || : > secrets/backup_age.pub; mkdir -p backups
	@[ "$$(wc -l < secrets/jwt_secret)" -eq 0 ] && grep -Eqx '[0-9a-f]{64,}' secrets/jwt_secret || { \
	  echo "secrets/jwt_secret must be one line of 64 or more hex characters (P2.4). On a new installation delete it and"; \
	  echo "run make secrets again; the database keeps the key it was given first, so then make reset as well."; exit 1; }
	@# P2.6: PostgREST reads its connection, with the authenticator's current password, from a file: written again, whole,
	@# whenever that password changed (migrate gives the role the password of the file)
	@umask 077; uri=$$(printf 'postgres://authenticator:%s@db:5432/sync' "$$(cat secrets/authenticator_password)"); \
	  [ "$$(cat secrets/api_db_uri 2>/dev/null)" = "$$uri" ] || { printf '%s' "$$uri" > secrets/api_db_uri.new && mv -f secrets/api_db_uri.new secrets/api_db_uri; }

docker:
	@docker info >/dev/null 2>&1 || { echo "Docker is not running. Open Docker Desktop, wait until it is ready, then try again."; exit 1; }
