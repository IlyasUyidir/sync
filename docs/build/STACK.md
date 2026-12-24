# Sync — Stack

One item per line. Versions are exact. Rules: INDEX.md.

## S Policy

- S.1: Every version is exact: never a range, never `latest`, never a floating major tag.
- S.2: Every image is referenced as `<name>:<tag>@<digest>`, with the digest of the multi-platform index; `scripts/pin_images.py` writes the digests into this file, and they are committed.
- S.3: npm: `.npmrc` holds `save-exact=true` and `engine-strict=true`; `web/package-lock.json` is committed; installs use `npm ci`.
- S.4: No runtime or dev dependency outside this file is added without first adding it here.
- S.5: To change a version: edit this file, run `scripts/pin_images.py`, rebuild, run every test.

## H Host

- H.1: Development machine: macOS on Apple Silicon (arm64), 8 GB RAM.
- H.2: Docker Desktop, engine 29.0.1 or later, Compose 2.40 or later, at least 3.5 GB of memory for its VM.
- H.3: At least 20 GB of free disk.
- H.4: Node 26.12.1 and npm 11.20.0 on the host, for `web/` scripts outside Docker.
- H.5: python3 on the host, for `scripts/*.py`.
- H.6: Compose memory limits: `db` 1024 MB, `api` 128 MB, `web` 128 MB, `jobs` 256 MB, `migrate` 128 MB.

## I Images

- I.1: `postgres:16.16-trixie@sha256:ce81150802644ddfac1db4da9e63be6f2a3818aa6ee98a7a28838aeea65dc37a`: base of `db/Dockerfile`.
- I.2: `db/Dockerfile` installs `postgresql-16-pgtap` version 1.3.4 from the PGDG apt repository already configured in I.1.
- I.3: The `pgtap` extension is created only by the test runner, in the test database; never by a migration.
- I.4: `postgrest/postgrest:v16.0@sha256:45674266ef004bc6676f98b12132f1da042de8b5237eff4e7af3c7bf6c510bfb`: service `api`.
- I.5: `caddy:2.11.9-builder@sha256:cda07fe9d82728c7ac44d844306d435e98131423dc7b114f05a8a8ecfff94707`: stage 1 of `caddy/Dockerfile`, running `xcaddy build v2.11.9 --with github.com/mholt/caddy-ratelimit@v0.1.0`.
- I.6: `node:26.12.1-alpine@sha256:40cd011b55415bc894e45b02fdd5a5dfde056921b7d23a64c74f80497af48797`: stage 2 of `caddy/Dockerfile`, running `npm ci` and `npm run build` in `web/`.
- I.7: `caddy:2.11.9@sha256:4851e54a46b206517c574821bb5cc67f170d2156041e9fbc4c9193b45e84a75b`: final stage of `caddy/Dockerfile` (service `web`), with the stage 1 binary and the stage 2 `web/dist`.
- I.8: `ghcr.io/amacneil/dbmate:2.38.0@sha256:3937d2826e8189ed1f8cd58331f1f0711721ee10ac4c3d5d5f754fbe37e851ff`: service `migrate`.
- I.9: `postgres:16.16-alpine@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d`: base of `jobs/Dockerfile`, which adds `age`, `flock`, `jq`, `supercronic` and `tzdata` with `apk add --no-cache`: services `jobs`, `restore` and `test-jobs`.
- I.10: `mcr.microsoft.com/playwright:v1.65.2-noble@sha256:d25b33f3d4d72b7cdc149823ebe8ced8df5d9cd2ceb543cfc92e1bfac071d2e5`: CI job running the end-to-end tests.

## W Web packages (`web/package.json`)

- W.1: dependencies: `react` 19.3.1, `react-dom` 19.3.1, `react-router` 8.5.3.
- W.2: dependencies: `exceljs` 4.4.0, `@react-pdf/renderer` 4.9.2, `pdfjs-dist` 6.5.438.
- W.3: dependencies: `@ibm/plex-sans` 2.0.0, `@ibm/plex-sans-arabic` 1.1.0, `@ibm/plex-mono` 2.5.0, for exported PDFs only; the screen font is a file taken from the mockup (`platform/frontend.md`).
- W.4: devDependencies: `vite` 8.4.1, `@vitejs/plugin-react` 6.3.1, `typescript` 6.0.3.
- W.5: devDependencies: `@types/react` 19.3.3, `@types/react-dom` 19.3.0.
- W.6: devDependencies: `vitest` 5.1.2, `jsdom` 31.0.1, `@playwright/test` 1.65.2, `@types/node` 26.6.12 (types of the end-to-end tests and configs).
- W.7: devDependencies: `eslint` 10.16.0, `@eslint/js` 10.0.1, `typescript-eslint` 8.74.0, `eslint-plugin-react-hooks` 7.1.1, `globals` 17.15.0.
- W.8: `package.json` `engines`: `"node": "26.12.1"`.
- W.9: `@react-pdf/renderer`, `exceljs` and `pdfjs-dist` are loaded with dynamic `import()` only (F11.1).
- W.10: The pdf.js worker is served from the app's own build output (`worker-src 'self'`).

## A CI

- A.1: GitHub Actions runner `ubuntu-24.04`.
- A.2: Each action is pinned by full commit SHA with its version tag in a trailing comment, at the latest release on the day the CI workflow is first written.
- A.3: The dependency audit is `npm audit --audit-level=high` in `web/`.
