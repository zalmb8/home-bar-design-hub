---
id: STR-002
type: str
title: "Implement Fail-Fast Environment Validation, Drizzle PG Pool, and Startup Instrumentation"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-22
repos: [home-bar-app]
links:
  parent: [EPC-001]
  implements: [CMP-001, CMP-005]
  governed_by: [NFR-001, NFR-002, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# STR-002: Implement Fail-Fast Environment Validation, Drizzle PG Pool, and Startup Instrumentation

## Goal
Implement fail-fast Zod environment validation (`src/env.ts`), the Drizzle ORM + `pg` lazy connection pool with `<= 3s` statement timeout (`src/db/index.ts` and `src/db/schema/index.ts`), global privacy and request-correlation middleware (`src/middleware.ts`), Node.js startup instrumentation (`src/instrumentation.ts` running a `libheif` HEIC decode self-check and the registered startup/shutdown hooks), and the `GET /api/health` liveness/readiness endpoint.

## Scope
**In Scope:**

- `src/env.ts` fail-fast Zod schema covering every runtime variable across `ADR-001`–`ADR-004`, with fail-closed `COHOST_ALLOWLIST` parsing and secret-redacted startup diagnostics.
- `src/db/index.ts` lazy Drizzle + `pg.Pool` singleton with `<= 3000ms` statement timeout, `DbClient` / `DbTransaction` / `DbExecutor` shared types, and `checkDbReadiness` / `closeDb` lifecycle helpers.
- `src/db/schema/index.ts` canonical schema barrel (created empty by `STR-001`; each schema story adds its own export line).
- `src/middleware.ts` emitting `X-Robots-Tag: noindex, nofollow`, server-generated `X-Request-Id`, production `Strict-Transport-Security`, and `X-Content-Type-Options: nosniff` on every HTTP route.
- `src/instrumentation.ts` Node.js startup sequence executing env validation, embedded HEIC fixture decode self-check via `sharp` (`ADR-003` §2.4), and the startup/shutdown hook registry (`GET /api/health` owns PostgreSQL readiness checks).
- `src/app/api/health/route.ts` unauthenticated Railway health-check endpoint reporting liveness, PostgreSQL readiness, and `libheif` probe status with zero household data or secrets.

**Out of Scope:**

- `DOM-001`–`DOM-006` table definitions (`EPC-002`–`EPC-006`).
- `src/modules/access/bootstrap.ts` and its hook registration (`STR-007`); sweeper hook registration (`STR-015`).
- DB-backed request authentication (`authenticateRequest`), CSRF checking, and rate-limiting (`EPC-002` `STR-009`).
- Shared HTTP error envelope and pagination/cookie helpers (`STR-003`).

## Target Files / Modules
- `home-bar-app:src/env.ts`
- `home-bar-app:src/db/index.ts`
- `home-bar-app:src/db/schema/index.ts`
- `home-bar-app:src/middleware.ts`
- `home-bar-app:src/instrumentation.ts`
- `home-bar-app:src/app/api/health/route.ts`

## Implementation Details
1. **Fail-Fast Environment Validation (`src/env.ts`):**
   - Export `parseEnv(raw: NodeJS.ProcessEnv = process.env): Env` (pure, testable), cached `getEnv(): Env`, and `resetEnvForTest(): void` (clears the cache). **Every consumer calls `getEnv()`**; there is no bare `env` export, and nothing calls `getEnv()` at module import time.
   - `Env` field names equal the variable names below (`env.COHOST_ALLOWLIST`, `env.TRUSTED_PROXY_IP_HEADER`, and so on), plus the derived `APP_SIGNING_SECRET_BYTES: Buffer`.
   - On validation failure, throw `EnvValidationError` listing **only** variable names and human-readable validation reasons—**never** printing secret values (`APP_SIGNING_SECRET`, `DATABASE_URL`, `GOOGLE_CLIENT_SECRET`, `S3_SECRET_ACCESS_KEY`) or `COHOST_ALLOWLIST` emails to stdout/stderr (`CMP-001` Failure Modes, `NFR-001`).
   - Exact Zod schema rules:
     - `APP_ENV`: `z.enum(["development", "test", "production"]).default("development")`.
     - `PORT`: `z.coerce.number().int().min(1).max(65535).default(3000)`.
     - `DATABASE_URL`: required `z.string().min(1)` matching `/^postgres(ql)?:\/\//i`.
     - `DB_STATEMENT_TIMEOUT_MS`: `z.coerce.number().int().min(500).max(3000).default(3000)` (`<= 3s` ceiling per `CMP-001` Failure Modes).
     - `APP_ORIGIN`: required valid URL normalized without trailing slash; in `production`, `new URL(val).protocol` MUST equal `"https:"` (`ADR-002` §1).
     - `APP_SIGNING_SECRET`: required non-empty string decoding to **`>= 32 bytes` (`>= 256 bits`)** (`ADR-002` §1). Accept either `>= 64` hexadecimal chars (`^[0-9a-fA-F]{64,}$` decoded as hex) or base64/base64url decoding to `>= 32` bytes; keep the string and expose the decoded `APP_SIGNING_SECRET_BYTES: Buffer`. Reject weak/short secrets and never default to an empty/static secret.
     - `COHOST_ALLOWLIST`: optional string defaulting to `""` (**fail-closed empty `ReadonlySet<string>`** when unset per `CMP-001`). Split on `,`, trim whitespace, lowercase, discard empty segments, validate each non-empty entry as a valid email address (`z.string().email()`), and expose it as `COHOST_ALLOWLIST: ReadonlySet<string>`.
     - `GOOGLE_CLIENT_ID`: required `z.string().min(1)`.
     - `GOOGLE_CLIENT_SECRET`: required `z.string().min(1)`.
     - `COHOST_SESSION_GENERATION`: `z.string().trim().min(1).max(64).default("1")` (`ADR-002` §1, `DOM-001`).
     - `API_TOKEN_GENERATION`: `z.string().trim().min(1).max(64).default("1")` (`ADR-002` §1, `DOM-002`).
     - `TRUSTED_PROXY_IP_HEADER`: lowercase HTTP header name (`string | undefined`); **required when `NODE_ENV === "production"`**, optional in `development`/`test`. For a comma-separated `X-Forwarded-For` value, consumers take the rightmost entry, appended by Railway's single trusted edge proxy (`STR-009`).
     - `ALLOW_LOCAL_MEDIA_IN_PROD`: `"true" | "false"` parsed to `boolean`, default `false`.
     - `MEDIA_STORE_MODE`: `z.enum(["r2", "local"])`, defaulting to `"r2"` when `APP_ENV === "production"` and `"local"` otherwise.
     - Conditional `MediaBlobStore` checks (`superRefine`):
       - When `MEDIA_STORE_MODE === "r2"`: require `S3_ENDPOINT` (`https://` in `production`), `S3_BUCKET` (`min(1)`), `S3_ACCESS_KEY_ID` (`min(1)`), `S3_SECRET_ACCESS_KEY` (`min(1)`), and `S3_REGION` (default `"auto"`).
       - When `MEDIA_STORE_MODE === "local"`: require `LOCAL_MEDIA_DIR` (default `".local-media"` in `development`/`test`); when `APP_ENV === "production"`, reject unless `ALLOW_LOCAL_MEDIA_IN_PROD === true` (`ADR-003` §1).
     - `SKIP_STARTUP_CHECKS`: `"true" | "false"` parsed to `boolean`, default `false`, compared with `=== true`; MUST be rejected when `true` while `APP_ENV === "production"`.
2. **Lazy Drizzle + `pg` Pool (`src/db/index.ts`) & Schema Barrel (`src/db/schema/index.ts`):**
   - **No work at import time.** Export `getDb(): DbClient`, which reads `getEnv()` and creates the pool on first call, and `db: DbClient`, a `Proxy` that forwards every property access to `getDb()`. `next build` imports route modules with no runtime env set and must not throw.
   - On first use, create `pg.Pool` with `{ connectionString: env.DATABASE_URL, max: 10, idleTimeoutMillis: 30_000, connectionTimeoutMillis: 3_000, statement_timeout: env.DB_STATEMENT_TIMEOUT_MS, query_timeout: env.DB_STATEMENT_TIMEOUT_MS + 250 }` (`CMP-001` Failure Modes; the `+250ms` client-side margin ensures PostgreSQL cancels first with SQLSTATE `57014` while keeping a `<= 3.25s` hang backstop) and a `release` listener discarding any client released while busy or inside an open transaction.
   - Wrap with `drizzle(pool, { schema })` and cache pool/db instances on `globalThis` in `development` so Next.js HMR does not exhaust PostgreSQL connections.
   - Export exact shared types consumed by `EPC-002`–`EPC-006`:
     - `export type DbClient = NodePgDatabase<typeof schema>;`
     - `export type DbTransaction = Parameters<Parameters<DbClient["transaction"]>[0]>[0];`
     - `export type DbExecutor = DbClient | DbTransaction;`
   - Export `checkDbReadiness(timeoutMs = 2000): Promise<{ ok: boolean; latencyMs: number }>` executing `SELECT 1` with a bounded timeout and catching errors without throwing secrets or connection strings.
   - Export `closeDb(): Promise<void>` draining `pool.end()` cleanly for test teardown and CLI/process shutdown.
   - `src/db/schema/index.ts`: stays the barrel. `STR-004` adds `media-outbox`, `STR-006` adds `access`, and later schema stories add `catalog`, `reviews`, and `promotion` (18 canonical tables).
3. **Global Privacy & Correlation Middleware (`src/middleware.ts`):**
   - Match all routes (`matcher: ["/(.*)"]`) so HTML pages, `/api/*`, `/robots.txt`, `/enter/*`, `/auth/*`, and error responses all receive global security headers (`NFR-001`, `ADR-004` §1.1).
   - Generate a fresh server correlation ID per request: `req_${crypto.randomUUID().replaceAll("-", "")}` (never trusting unvalidated client `X-Request-Id` headers per `ADR-004` §1.1). Forward `x-request-id` onto the downstream request headers and attach `X-Request-Id` to the response.
   - Always attach on every response:
     - `X-Robots-Tag: noindex, nofollow` (`NFR-001`, `ADR-001`, `ADR-004`)
     - `X-Content-Type-Options: nosniff`
     - `Referrer-Policy: no-referrer` on `/enter/*` and `/auth/google/*`, else `strict-origin-when-cross-origin` (`CTR-002`)
     - `Strict-Transport-Security: max-age=31536000; includeSubDomains` when `process.env.APP_ENV === "production"` (`ADR-002` §1).
4. **Startup Instrumentation (`src/instrumentation.ts`):**
   - Export `assertLibheifAvailable(): Promise<void>`: decode a bundled minimal valid HEVC HEIC buffer (`Buffer.from(MINIMAL_HEIC_BASE64, "base64")`) with `sharp(buf).webp({ quality: 80 }).toBuffer()` and throw unless the output has `width > 0 && height > 0`. Checking `sharp.format.heif` alone is not sufficient. Cache the outcome for `GET /api/health`.
   - Export `registerStartupHook(name: string, fn: () => Promise<void | (() => void | Promise<void>)>)` and `registerShutdownHook(name: string, fn: () => void | Promise<void>)`. A function returned by a startup hook is registered as that hook's teardown. Hooks run once, awaited, in registration order; a throwing startup hook aborts boot.
   - `register()` acts only when `process.env.NEXT_RUNTIME === "nodejs"` and imports Node-only modules dynamically. In order: (1) `getEnv()`; (2) unless `env.SKIP_STARTUP_CHECKS === true`, `assertLibheifAvailable()`; (3) run startup hooks; (4) on `SIGTERM`/`SIGINT`, run shutdown hooks, then `closeDb()`.
   - Any error in `register()` is logged (variable names and reasons only) and followed by `process.exit(1)`, so a bad rollout cannot keep serving and Railway keeps the previous healthy deployment (`ADR-003` §2.4).
   - This story registers no hooks. `STR-007` adds the `bootstrapGuestAccessPolicy` (fail-fast) and `reconcileApiTokenGeneration` (warn and continue) registrations to this file; `STR-015` adds the outbox retry and orphan sweepers with their teardown.
5. **Health Check Route (`src/app/api/health/route.ts`):**
   - Export `dynamic = "force-dynamic"` and `GET(req: Request)`:
   - Calls `checkDbReadiness(2000)` and reads cached `libheif` probe state (running `assertLibheifAvailable()` lazily if not yet probed in dev/test).
   - Healthy (`postgres` ok AND `libheif` ok) → `200 OK`:
     ```json
     {
       "status": "ok",
       "checks": { "postgres": "ok", "libheif": "ok" },
       "serverTime": "2026-12-19T12:00:00Z"
     }
     ```
   - Unhealthy (`postgres` unreachable/timed out OR `libheif` failed) → `503 Service Unavailable`:
     ```json
     {
       "status": "degraded",
       "checks": { "postgres": "unavailable", "libheif": "ok" },
       "serverTime": "2026-12-19T12:00:00Z"
     }
     ```
   - Always attaches `Content-Type: application/json; charset=utf-8`, `Cache-Control: no-store`, `X-Robots-Tag: noindex, nofollow`, and `X-Request-Id`. Never exposes `DATABASE_URL`, env values, allowlist emails, or household data (`NFR-001`).

## Acceptance Criteria
- [ ] `parseEnv` rejects a missing `TRUSTED_PROXY_IP_HEADER` when `NODE_ENV=production`, missing `DATABASE_URL`, missing/short (`< 256-bit`) `APP_SIGNING_SECRET`, HTTP `APP_ORIGIN` in `production`, missing `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET`, or missing `S3_*` vars when `MEDIA_STORE_MODE=r2`, without printing any secret value in error messages.
- [ ] Omitting `COHOST_ALLOWLIST` yields an empty `ReadonlySet` (`size === 0`, fail-closed) and non-empty lists trim, lowercase, and reject malformed emails.
- [ ] Drizzle `pg.Pool` enforces `statement_timeout <= 3000ms`, cancelling queries like `SELECT pg_sleep(5)` within `~3s`, and exports `getDb`, `db`, `DbClient`, `DbTransaction`, and `DbExecutor`; importing `src/db/index.ts` with no env set does not throw.
- [ ] `src/middleware.ts` attaches `X-Robots-Tag: noindex, nofollow` and server-generated `X-Request-Id` to every response, and emits `Strict-Transport-Security` when `APP_ENV=production`.
- [ ] `assertLibheifAvailable()` decodes the bundled HEIC fixture to WebP inside the `STR-001` container and throws cleanly if HEIC decode fails; registered startup and shutdown hooks run in order.
- [ ] `GET /api/health` returns `200 OK` with `{ status: "ok", checks: { postgres: "ok", libheif: "ok" }, serverTime }` when PostgreSQL is reachable and `503 Service Unavailable` with `Cache-Control: no-store` when PostgreSQL is unavailable.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `APP_SIGNING_SECRET` is missing, empty, or `< 256 bits` (e.g., 16-byte string) | `parseEnv` throws `EnvValidationError` naming only `APP_SIGNING_SECRET` (zero secret value logged); container startup aborts non-zero. |
| `APP_ENV=production` with `APP_ORIGIN=http://bar.example.com` or `SKIP_STARTUP_CHECKS=true` | `parseEnv` rejects both immediately at boot (`ADR-002` §1). |
| `COHOST_ALLOWLIST` unset or blank string (`" , "`) | Parses to empty `ReadonlySet` (`size === 0`), failing closed on all Co-Host routes (`CMP-001`). |
| `libheif` / HEVC decoder unavailable at container startup | `assertLibheifAvailable()` throws during `register()`, aborting container startup so Railway keeps the previous healthy deployment (`ADR-003` §2.4). |
| PostgreSQL slow query exceeds `DB_STATEMENT_TIMEOUT_MS` (`3000ms`) | PostgreSQL terminates statement with SQLSTATE `57014` (`query_canceled`), freeing pool slot cleanly (`CMP-001`). |
| PostgreSQL unreachable during `GET /api/health` | Returns `503 Service Unavailable` with `{ status: "degraded", checks: { postgres: "unavailable", libheif: ... }, serverTime }` and `Cache-Control: no-store` (zero DB URLs or stack traces leaked). |
| Client supplies untrusted `X-Request-Id` header | Middleware ignores client value and generates a fresh server correlation ID `req_<id>`, preventing log-injection spoofing (`ADR-004` §1.1). |

## Verification
- Verified by `VER-001` (`home-bar-app:tests/foundation/env.test.ts`, `home-bar-app:tests/foundation/runtime-health.integration.test.ts`, and container startup fail-fast & `libheif` probe checks).
