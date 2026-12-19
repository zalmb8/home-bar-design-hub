---
id: STR-001
type: str
title: "Scaffold Next.js Standalone Monolith, Dockerfile with libheif, and Local Postgres Stack"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  parent: [EPC-001]
  implements: [CMP-001, CMP-005]
  governed_by: [NFR-001, NFR-002, NFR-004, ADR-001, ADR-003]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# STR-001: Scaffold Next.js Standalone Monolith, Dockerfile with libheif, and Local Postgres Stack

## Goal
Bootstrap the greenfield `home-bar-app` full-stack TypeScript repository with Next.js App Router (`output: "standalone"`), React 19, Tailwind CSS, a multi-stage `node:22-slim` `Dockerfile` compiling `sharp` against system `libvips` + `libheif` for HEIC/HEIF decoding, a local PostgreSQL 16 `docker-compose.yml` stack, Vitest + Playwright test configurations, `public/robots.txt`, and a `360px`+ mobile-first root layout.

## Scope
**In Scope:**

- Initialize `home-bar-app` Node.js 22 LTS package metadata, TypeScript `strict` config, Next.js App Router standalone config, Drizzle Kit config, and `.env.example`.
- Wire all required `package.json` scripts (`dev`, `build`, `start`, `typecheck`, `lint`, `test`, `test:integration`, `test:e2e`, `db:generate`, `db:migrate`, `cli:signout-all-cohosts`, `cli:revoke-all-api-tokens`).
- Author multi-stage `Dockerfile` (`node:22-slim` + system `libvips` + `libheif` + `libde265` so `sharp` decodes iPhone HEIC/HEIF natively inside a `512 MB` container) packaging Next.js standalone output, SQL migrations, `scripts/backup-raw.sh`, and `/usr/local/bin/homebar` CLI wrapper.
- Author `docker-compose.yml` providing PostgreSQL 16 (with health check), a dedicated test database (`homebar_test`), local media volume mount, and an optional `app` service constrained to `512 MB` RAM.
- Configure `vitest.config.ts` (unit + PG 16 integration projects) and `playwright.config.ts` (`360px` mobile and `1080p` TV display projects).
- Create disallow-all `public/robots.txt` (`NFR-001`) and `360px`+ mobile-first `src/app/layout.tsx` + `src/app/globals.css` (`NFR-002`).

**Out of Scope:**

- Environment validation (`src/env.ts`), Drizzle pool (`src/db/index.ts`), `src/middleware.ts`, `src/instrumentation.ts`, and `/api/health` (`STR-002`).
- Shared HTTP helpers and OpenAPI registry (`STR-003`).
- `MediaBlobStore` and `media_deletion_outbox` schema (`STR-004`).
- CLI and backup script implementations (`STR-005`).
- Any domain pages, auth routes, or `/api/v1/*` handlers (`EPC-002`–`EPC-006`).

## Target Files / Modules
- `home-bar-app:package.json`
- `home-bar-app:tsconfig.json`
- `home-bar-app:next.config.ts`
- `home-bar-app:drizzle.config.ts`
- `home-bar-app:Dockerfile`
- `home-bar-app:docker-compose.yml`
- `home-bar-app:vitest.config.ts`
- `home-bar-app:playwright.config.ts`
- `home-bar-app:public/robots.txt`
- `home-bar-app:src/app/layout.tsx`
- `home-bar-app:src/app/globals.css`
- `home-bar-app:.env.example`

## Implementation Details
1. **`package.json` & Dependencies (`ADR-001`, `ADR-002`, `ADR-003`, `ADR-004`):**
   - Set `"engines": { "node": ">=22.0.0 <23.0.0" }`, `"private": true`, and `"type": "module"`.
   - Core runtime dependencies: `next` (`^15.x`, App Router), `react` (`^19.x`), `react-dom` (`^19.x`), `drizzle-orm`, `pg`, `zod`, `@asteasolutions/zod-to-openapi`, `sharp`, `@aws-sdk/client-s3`, `jose`, `tar-stream` (or equivalent streaming tar writer for `EPC-003`), and `uuid` (or UUIDv7 generator).
   - Dev dependencies: `typescript`, `@types/node`, `@types/react`, `@types/react-dom`, `@types/pg`, `drizzle-kit`, `tailwindcss`, `@tailwindcss/postcss`, `vitest`, `@playwright/test`, `tsx`, `esbuild` (for bundling `scripts/homebar-cli.ts` into `dist/scripts/homebar-cli.js`), `eslint`, `eslint-config-next`.
   - Define exact scripts:
     - `"dev": "next dev"`
     - `"build": "next build && esbuild scripts/homebar-cli.ts --bundle --platform=node --target=node22 --format=esm --packages=external --outfile=dist/scripts/homebar-cli.js"`
     - `"start": "node .next/standalone/server.js"`
     - `"typecheck": "tsc --noEmit"`
     - `"lint": "next lint"`
     - `"test": "vitest run --project unit"`
     - `"test:integration": "vitest run --project integration"`
     - `"test:e2e": "playwright test"`
     - `"db:generate": "drizzle-kit generate"`
     - `"db:migrate": "drizzle-kit migrate"`
     - `"cli:signout-all-cohosts": "tsx scripts/homebar-cli.ts auth signout-all-cohosts"`
     - `"cli:revoke-all-api-tokens": "tsx scripts/homebar-cli.ts auth revoke-all-api-tokens"`
2. **`tsconfig.json`:**
   - Enable `"strict": true`, `"noUncheckedIndexedAccess": true`, `"noEmit": true`, `"isolatedModules": true`, `"moduleResolution": "bundler"`, `"jsx": "preserve"`, `"target": "ES2022"`, and `"paths": { "@/*": ["./src/*"] }`.
   - Include `next-env.d.ts`, `src/**/*.ts`, `src/**/*.tsx`, `scripts/**/*.ts`, and `tests/**/*.ts`.
3. **`next.config.ts`:**
   - Export `NextConfig` with:
     - `output: "standalone"` (`ADR-001` §1)
     - `images: { unoptimized: true }` (Home Bar generates and serves its own gated WebP derivatives via `sharp` and `/api/v1/media/*` per `ADR-003`, never exposing Next.js image optimization proxy)
     - `serverExternalPackages: ["sharp", "pg"]` so native `libvips` bindings and `pg` resolve cleanly in standalone output
     - `poweredByHeader: false`
4. **`drizzle.config.ts`:**
   - Configure `defineConfig({ dialect: "postgresql", schema: "./src/db/schema/index.ts", out: "./drizzle", dbCredentials: { url: process.env.DATABASE_URL ?? "" }, strict: true, verbose: true })`.
5. **Multi-Stage `Dockerfile` (`node:22-slim` + System `libvips` & `libheif` per `ADR-001` & `ADR-003`):**
   - **Important `libheif` constraint:** Prebuilt `sharp` Linux binaries omit HEVC/HEIC decoders by default. The `deps` and `builder` stages MUST install Debian `libvips-dev`, `libheif-dev`, `libde265-dev`, `pkg-config`, `python3`, `make`, and `g++`, and build `sharp` against the system `libvips` (`SHARP_FORCE_GLOBAL_LIBVIPS=1 npm ci`) so `libheif` HEIC/HEIF decoding is genuinely active at runtime.
   - **`runner` stage (`node:22-slim`):**
     - Install minimal runtime libraries: `libvips42` (or distro-appropriate `libvips` runtime package), `libheif1`, `libde265-0`, `ca-certificates`, `postgresql-client` (optional/lightweight if running `backup-raw.sh` inside container), `curl`. Clean `/var/lib/apt/lists/*`.
     - Create non-root user `nextjs` (`uid 1001`, `gid 1001`).
     - Copy `.next/standalone` to `/app`, `.next/static` to `/app/.next/static`, `public` to `/app/public`, `drizzle` to `/app/drizzle`, `dist/scripts/homebar-cli.js` to `/app/dist/scripts/homebar-cli.js`, and `scripts/backup-raw.sh` (`chmod +x`) to `/app/scripts/backup-raw.sh`.
     - Install executable wrapper `/usr/local/bin/homebar` running `#!/bin/sh\nexec node /app/dist/scripts/homebar-cli.js "$@"` so operators can execute `homebar auth signout-all-cohosts` and `homebar auth revoke-all-api-tokens` directly in container exec (`ADR-002`).
     - Set `ENV NODE_ENV=production PORT=3000 HOSTNAME=0.0.0.0 NODE_OPTIONS="--max-old-space-size=384"` (leaving headroom for native `libvips` buffers inside Railway Hobby's `512 MB` RAM budget per `ADR-001`).
     - Run as `USER nextjs`, `EXPOSE 3000`, `HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 CMD curl -fsS http://127.0.0.1:3000/api/health || exit 1`, `CMD ["node", "server.js"]`.
6. **`docker-compose.yml` (`ADR-001` §4):**
   - `postgres` service: image `postgres:16-alpine`, ports `"5432:5432"`, `POSTGRES_USER=homebar`, `POSTGRES_PASSWORD=homebar`, `POSTGRES_DB=homebar`, named volume `pg_data`, health check `pg_isready -U homebar -d homebar`.
   - `postgres_test` service (or init SQL creating `homebar_test`): port `"5433:5432"` with `tmpfs: /var/lib/postgresql/data` for fast, clean `VER-001`–`VER-006` integration runs without polluting local dev data.
   - Optional `app` service under `profiles: ["container"]` building `.`, mounting local media volume `./.local-media:/var/lib/homebar/media`, setting `mem_limit: 512m`, depending on healthy `postgres`, so container verification matches Railway Hobby constraints.
7. **`vitest.config.ts` & `playwright.config.ts`:**
   - `vitest.config.ts`: resolve `@` → `./src`; define two projects:
     - `unit`: `include: ["tests/**/*.test.ts"]`, `exclude: ["tests/**/*.integration.test.ts", "tests/**/*.e2e.spec.ts"]`, `environment: "node"`.
     - `integration`: `include: ["tests/**/*.integration.test.ts"]`, `environment: "node"`, `testTimeout: 30_000`, `fileParallelism: false` (prevents cross-file PostgreSQL schema/table contention during migration and restore tests).
   - `playwright.config.ts`: `testDir: "./tests"`, `testMatch: "**/*.e2e.spec.ts"`, `baseURL: process.env.PLAYWRIGHT_BASE_URL ?? "http://127.0.0.1:3000"`, projects:
     - `mobile-360`: `viewport: { width: 360, height: 800 }`, `isMobile: true`, `hasTouch: true` (`NFR-002`).
     - `display-1080p`: `viewport: { width: 1920, height: 1080 }` (`NFR-003`).
8. **`public/robots.txt` (`NFR-001`):**
   - Exact content:
     ```text
     User-agent: *
     Disallow: /
     ```
9. **`src/app/layout.tsx` & `src/app/globals.css` (`NFR-001`, `NFR-002`):**
   - Export Next.js `metadata: Metadata = { title: "Home Bar", robots: { index: false, follow: false } }` and `viewport: Viewport = { width: "device-width", initialScale: 1 }`.
   - Render `<html lang="en">` and `<body className="min-h-dvh w-full overflow-x-hidden bg-neutral-950 text-neutral-100 antialiased">{children}</body>` so `360px` viewports have `0px` horizontal overflow (`scrollWidth <= clientWidth`) and zero Cocktail, photo, or Review data leaks in the root shell.
10. **`.env.example`:**
    - Document every environment variable validated by `STR-002` (`APP_ENV`, `APP_ORIGIN`, `PORT`, `DATABASE_URL`, `DB_STATEMENT_TIMEOUT_MS`, `APP_SIGNING_SECRET`, `COHOST_ALLOWLIST`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `COHOST_SESSION_GENERATION`, `API_TOKEN_GENERATION`, `TRUSTED_PROXY_IP_HEADER`, `MEDIA_STORE_MODE`, `LOCAL_MEDIA_DIR`, `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`) with clearly non-functional placeholder comments and zero real credentials.

## Acceptance Criteria
- [ ] `npm run typecheck`, `npm run lint`, and `npm run build` succeed in `home-bar-app` producing `.next/standalone/server.js` and `dist/scripts/homebar-cli.js`.
- [ ] `docker build` succeeds on `Dockerfile`, runs as non-root `nextjs`, exposes `/usr/local/bin/homebar`, and decodes a valid HEIC/HEIF buffer via `sharp` inside the built image without errors (`ADR-003`).
- [ ] `docker compose up -d postgres postgres_test` starts healthy PostgreSQL 16 instances reachable from local dev and Vitest integration runs.
- [ ] `GET /robots.txt` serves exact `User-agent: *\nDisallow: /` (`NFR-001`).
- [ ] Root layout renders cleanly at `360px` viewport width with `document.documentElement.scrollWidth <= 360`, `<meta name="robots" content="noindex, nofollow">`, and zero unauthenticated Cocktail data (`NFR-001`, `NFR-002`).
- [ ] `vitest.config.ts` separates `unit` and `integration` projects cleanly, and `playwright.config.ts` defines `mobile-360` and `display-1080p` projects.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Prebuilt `sharp` Linux binary lacks HEIC/HEVC codec in Docker image | `Dockerfile` builds `sharp` with `SHARP_FORCE_GLOBAL_LIBVIPS=1` against system `libvips-dev` + `libheif-dev` + `libde265-dev`; missing codec fails build/startup verification in `STR-002` and `VER-001`. |
| Container memory pressure on `512 MB` Railway Hobby tier | `NODE_OPTIONS="--max-old-space-size=384"` bounds V8 heap, reserving `~128 MB` for native `libvips` buffers and OS overhead (`ADR-001`). |
| Next.js standalone tracer omits native `sharp` / `pg` modules | `serverExternalPackages: ["sharp", "pg"]` in `next.config.ts` ensures native modules remain loadable in `.next/standalone`. |
| Local developer runs `npm run db:generate` without `DATABASE_URL` | `drizzle.config.ts` falls back safely to empty string for schema-diff generation while `db:migrate` fails fast with a clear missing-URL error. |
| Crawler fetches `/robots.txt` or root `/` | `/robots.txt` returns `200 OK` with `Disallow: /`; root layout emits `noindex, nofollow` meta tags (paired with HTTP `X-Robots-Tag` from `STR-002`). |

## Verification
- Verified by `VER-001` (`home-bar-app:tests/foundation/runtime-health.integration.test.ts` plus Docker image build, `libheif` HEIC decode container probe, and `360px` root layout check).
