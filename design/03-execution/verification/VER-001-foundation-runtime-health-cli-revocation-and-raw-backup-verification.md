---
id: VER-001
type: ver
title: "Foundation Runtime Health, CLI Revocation, and Raw Backup Verification"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# VER-001: Foundation Runtime Health, CLI Revocation, and Raw Backup Verification

## Purpose
Deterministically verify all foundation deliverables in `EPC-001` (`STR-001`–`STR-005`) and answer the verification obligations of `REV-009 [D1]` (foundation layout/runtime) and `REV-009 [D2]` (CLI revocations and offline raw backup/restore):

1. Greenfield Next.js standalone build, `360px` mobile-first root shell, `robots.txt`, and `node:22-trixie-slim` container image with genuine `libvips` + `libheif` HEIC/HEIF decode support (`STR-001`, `ADR-001`, `ADR-003`).
2. Fail-fast Zod environment validation (including secret-redacted diagnostics and fail-closed `COHOST_ALLOWLIST`), Drizzle/PG 16 `<= 3s` statement timeout, global `X-Robots-Tag` / `X-Request-Id` / HSTS middleware, startup `libheif` self-check, and `/api/health` (`STR-002`).
3. Shared `ADR-004` JSON error envelope (all 34 error codes, `400 BAD_REQUEST` `csrf_origin_mismatch`, `401 DISPLAY_SESSION_*` vs. `403 FORBIDDEN_SCOPE` / `403 PROMOTION_DISPLAY_REQUIRED`), strict non-clamping pagination (`1..100`, `offset >= 0`), canonical headers, secure cookie serialization, and static OpenAPI 3.1.0 registry (`STR-003`).
4. Provider-agnostic `MediaBlobStore` (`LocalFsMediaBlobStore` round-trip + `R2MediaBlobStore` private-only S3 client behavior) and `media_deletion_outbox` Drizzle migration (`STR-004`).
5. Container-packaged `homebar auth signout-all-cohosts` and `homebar auth revoke-all-api-tokens` emergency CLI entrypoints (zero stale sessions/tokens accepted, zero CLI token-minting subcommands) and `scripts/backup-raw.sh` end-to-end backup + fresh-DB restore round-trip proving `0` emails, `0` excluded secret tables, intact foreign keys, and post-restore idempotent `GuestAccessPolicy` bootstrap (`STR-005`).

## Harness & Execution Command
All automated Vitest unit and integration suites live under `home-bar-app:tests/foundation/`:
- `home-bar-app:tests/foundation/env.test.ts`
- `home-bar-app:tests/foundation/http-primitives.test.ts`
- `home-bar-app:tests/foundation/blob-store.test.ts`
- `home-bar-app:tests/foundation/runtime-health.integration.test.ts`
- `home-bar-app:tests/foundation/cli-revocation.integration.test.ts`
- `home-bar-app:tests/foundation/backup-raw.integration.test.ts`
- `home-bar-app:tests/foundation/root-shell.e2e.spec.ts`

Prerequisites on the host: Docker, Node.js 22, and `psql` / `pg_dump` major version `16` (`>= 16.10` recommended so host `psql` supports `\restrict`/`\unrestrict` emitted by `pg_dump` 16.16+; routed from `STR-005` review `COR-N2`). *(Note for Linux hosts in Step 4e: ensure `$BACKUP_OUT` is writable by container `uid 1001` `nextjs`, since `mktemp -d` defaults to `0700`; routed from `STR-005` review `COR-N3`.)*

```bash
# Repo: home-bar-app
export TEST_DATABASE_URL="postgresql://homebar:homebar@127.0.0.1:5433/homebar_test"
export APP_ENV=test APP_ORIGIN="http://127.0.0.1:3000"
export APP_SIGNING_SECRET="0000000000000000000000000000000000000000000000000000000000000001"
export GOOGLE_CLIENT_ID="test-client" GOOGLE_CLIENT_SECRET="test-secret" COHOST_ALLOWLIST="cohost@example.com"
export MEDIA_STORE_MODE=local LOCAL_MEDIA_DIR="$(mktemp -d)" TRUSTED_PROXY_IP_HEADER=x-forwarded-for

# 1. Static checks, build with no runtime env set, and unit suite
npm run typecheck
npm run lint
env -i PATH="$PATH" HOME="$HOME" npm run build
npx vitest run --project unit tests/foundation/

# 2. PostgreSQL 16 integration suite (all cases T1-T18 including post-restore bootstrap T18)
docker compose up -d --wait postgres_test
DATABASE_URL="$TEST_DATABASE_URL" npm run db:migrate
DATABASE_URL="$TEST_DATABASE_URL" npx vitest run --project integration tests/foundation/

# 3. 360px root shell and robots.txt (T6)
npx playwright test tests/foundation/root-shell.e2e.spec.ts --project=mobile-360

# 4. Container image build and probes
docker build -t home-bar-app:ver001 .
# 4a. Default CMD (node /app/server.js) with required variables omitted: must exit non-zero and name them
if out=$(docker run --rm -e APP_ENV=production home-bar-app:ver001 2>&1); then exit 1; fi
echo "$out" | grep -q APP_SIGNING_SECRET
echo "$out" | grep -q DATABASE_URL
# 4b. Decode a real HEVC HEIC fixture inside the image (T1)
docker run --rm -v "$PWD/tests/fixtures:/fixtures:ro" --entrypoint node home-bar-app:ver001 -e "
  require('sharp')('/fixtures/sample.heic').webp().toBuffer({ resolveWithObject: true })
    .then(({ info }) => { if (!(info.width > 0 && info.height > 0)) process.exit(1); })
    .catch((e) => { console.error(e.message); process.exit(1); });
"
# 4c. Packaged CLI rejects a minting subcommand (exit 2); pg_dump is major version 16
code=0; docker run --rm --entrypoint homebar home-bar-app:ver001 auth create-token || code=$?
test "$code" -eq 2
docker run --rm --entrypoint pg_dump home-bar-app:ver001 --version | grep -Eq ' 16\.'
# 4d. Release migration, then boot and serve /api/health inside 512 MB
CONTAINER_DB="postgresql://homebar:homebar@host.docker.internal:5433/homebar_test"
RUN_ENV=(--add-host=host.docker.internal:host-gateway -e DATABASE_URL="$CONTAINER_DB" -e APP_ENV -e APP_ORIGIN
  -e APP_SIGNING_SECRET -e GOOGLE_CLIENT_ID -e GOOGLE_CLIENT_SECRET -e COHOST_ALLOWLIST -e MEDIA_STORE_MODE
  -e LOCAL_MEDIA_DIR=/tmp/media -e TRUSTED_PROXY_IP_HEADER)
docker run --rm "${RUN_ENV[@]}" --entrypoint node home-bar-app:ver001 dist/scripts/migrate.js
docker run -d --name ver001-mem --memory=512m -p 3100:3000 "${RUN_ENV[@]}" home-bar-app:ver001
curl --retry 30 --retry-delay 1 --retry-all-errors -fsS http://127.0.0.1:3100/api/health
test "$(docker inspect -f '{{.State.OOMKilled}}' ver001-mem)" = "false"
test "$(docker exec ver001-mem id -un)" = "nextjs"
docker rm -f ver001-mem
# 4e. In-container backup-raw.sh round-trip: run the image's own PG 16 backup-raw.sh and restore into PG 16 (T16-T17)
BACKUP_OUT="$(mktemp -d)"
docker run --rm --add-host=host.docker.internal:host-gateway -v "$BACKUP_OUT:/backups" \
  -e DATABASE_URL="$CONTAINER_DB" -e MEDIA_STORE_MODE=local -e LOCAL_MEDIA_DIR=/tmp/media \
  --entrypoint /app/scripts/backup-raw.sh home-bar-app:ver001 --output-dir /backups --skip-media
tar -xzf "$BACKUP_OUT"/home-bar-raw-backup-*.tar.gz -C "$BACKUP_OUT"
docker compose exec -T postgres_test psql -U homebar -d postgres -c "DROP DATABASE IF EXISTS homebar_container_restore; CREATE DATABASE homebar_container_restore;"
RESTORE_URL="postgresql://homebar:homebar@127.0.0.1:5433/homebar_container_restore"
DATABASE_URL="$RESTORE_URL" npm run db:migrate
(cd "$BACKUP_OUT" && psql "$RESTORE_URL" --set ON_ERROR_STOP=1 -f sql/restore.sql)
docker compose exec -T postgres_test psql -U homebar -d postgres -c "DROP DATABASE homebar_container_restore;"
```

*Note on `T14`–`T17` (`cli-revocation.integration.test.ts` and `backup-raw.integration.test.ts`): before `EPC-002`–`EPC-006` land their migrations, the integration harness provisions the canonical 18-table SQL fixture schema (`DOM-001`–`DOM-006` + `media_deletion_outbox`) inside an isolated ephemeral PostgreSQL 16 database. Once those migrations exist, `VER-001` uses `npm run db:migrate` with zero fixture DDL. `T18` needs the real bootstrap and runs only after `STR-007`.*

## Test Matrix / Golden I/O
| Case ID | Input / Precondition | Expected Output / State |
| :--- | :--- | :--- |
| `T1` | `docker build` + `libheif` HEIC decode self-check (`assertLibheifAvailable()`) on a genuine HEIC/HEIF fixture inside the built `node:22-trixie-slim` container | Container builds cleanly (`USER nextjs`), HEIC fixture decodes to valid non-empty WebP (`width > 0`, `height > 0`) with exit code `0` (`STR-001`, `STR-002`, `ADR-003`). |
| `T2` | `parseEnv()` / container boot with missing `DATABASE_URL`, missing or `< 256-bit` `APP_SIGNING_SECRET`, `APP_ENV=production` + `APP_ORIGIN=http://...`, or `MEDIA_STORE_MODE=r2` missing `S3_BUCKET` | Throws `EnvValidationError` / exits non-zero before serving traffic; diagnostic names only invalid variable keys and contains `0` secret values (`STR-002`, `CMP-001`). |
| `T3` | `parseEnv()` with `COHOST_ALLOWLIST` unset, then with `" Alice@Example.com , bob@example.com "` | Unset → empty `ReadonlySet` (`size === 0`, fail-closed); populated → `Set { "alice@example.com", "bob@example.com" }`; malformed email `"not-an-email"` fails validation (`STR-002`, `NFR-001`). |
| `T4` | Drizzle PG pool executes `SELECT pg_sleep(5)` with default `DB_STATEMENT_TIMEOUT_MS=3000` | Query terminates within `<= 3.5s` with PostgreSQL SQLSTATE `57014` (`query_canceled`) and pool remains healthy for subsequent `SELECT 1` (`STR-002`, `CMP-001`). |
| `T5` | `GET /api/health` with healthy PostgreSQL 16, then with unreachable `DATABASE_URL` *(host integration test stubs the cached `libheif` probe result as `"ok"` because prebuilt host `sharp` lacks HEIC; Steps 4b and 4d prove genuine in-container `libheif: "ok"`)* | Healthy → `200 OK`, `{ status: "ok", checks: { postgres: "ok", libheif: "ok" }, serverTime }`, `Cache-Control: no-store`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id: req_*`; unreachable → `503 Service Unavailable`, `{ status: "degraded", checks: { postgres: "unavailable", libheif: "ok" }, serverTime }`, zero DB URLs or stack traces (`STR-002`, `ADR-001`). |
| `T6` | `GET /robots.txt` and `GET /` on `360px × 800px` viewport | `/robots.txt` returns `200 OK` with `User-agent: *\nDisallow: /` and `X-Robots-Tag: noindex, nofollow`; root shell renders `0px` horizontal overflow (`scrollWidth <= 360`), `<meta name="robots" content="noindex, nofollow">`, and zero Cocktail data (`STR-001`, `STR-002`, `NFR-001`, `NFR-002`). |
| `T7` | `toErrorResponse()` invoked across exactly 34 `ApiErrorCode`s, including `csrfOriginMismatchError()`, `unauthorized("DISPLAY_SESSION_REVOKED")`, `forbidden("FORBIDDEN_SCOPE")`, `forbidden("PROMOTION_DISPLAY_REQUIRED")`, `forbidden("API_TOKEN_ACTION_FORBIDDEN", ...)`, `conflict("CONFIRMATION_REQUIRED", ...)`, `conflict("CONFLICT", ...)`, the five named `AppError` subclasses, and an unexpected `new Error("SELECT * FROM user_profiles WHERE verified_email='a@b.com'")` | Exact `ADR-004` envelope `{ error: { code, message, retryable, requestId, details } }`; `csrfOriginMismatchError()` emits `400 BAD_REQUEST` with `{ reason: "csrf_origin_mismatch" }` (never `403 FORBIDDEN_SCOPE`); every response carries `Vary: Authorization, Cookie`; `retryable === true` **only** for `429`/`500`/`503`/`504`; unknown error emits `500 INTERNAL_ERROR` containing `0` SQL/email/stack fragments (`STR-003`, `ADR-004`, `REV-009 [G3]`). |
| `T8` | `parsePaginationParams()` with omitted params, valid `limit=25&offset=50`, and invalid inputs (`limit=0`, `limit=101`, `limit=-5`, `limit=10.5`, `limit=abc`, `offset=-1`, `offset=2.2`) | Omitted → `{ limit: 50, offset: 0 }`; valid → `{ limit: 25, offset: 50 }`; every invalid input throws `422 VALIDATION_ERROR` with `details.fields` bounds and **never** clamps (`STR-003`, `ADR-004`). |
| `T9` | `buildApiJsonHeaders()`, `buildConditionalJsonHeaders()`, `buildGatedMediaHeaders()`, `buildEntryRedirectHeaders()`, and `serializeSetCookie()` / `serializeClearCookie()` in `production` vs. `development` (`http://localhost:3000`) | Headers emit exact `ADR-003`/`ADR-004`/`CTR-002`/`CTR-007` `Cache-Control`, `Vary`, `X-Robots-Tag`, `X-RateLimit-*`, `Retry-After`, and `Referrer-Policy` values; cookies emit `HttpOnly; SameSite=Lax; Path=/` plus mandatory `Secure` in `production` (omitted only for non-prod `localhost`), and `appendSetCookie` preserves multiple `Set-Cookie` headers (`STR-003`, `ADR-002`). |
| `T10` | `buildOpenApiDocument()` from `src/lib/openapi/manifest.ts` | Returns valid OpenAPI `3.1.0` JSON with `BearerAuth`, `CoHostCookie`, `GuestPassCookie`, `DisplaySessionCookie`, `ApiErrorEnvelope`, and `PaginationMeta`, containing `0` live data or env secrets (`STR-003`, `ADR-004`). |
| `T11` | `LocalFsMediaBlobStore` round-trip: `put` WebP bytes at `cocktails/<uuid>/<uuid>/thumb.webp` and `avatars/<uuid>/<16-hex>.webp` → `getStream` → `listPrefix("cocktails/")` → `delete` → `getStream` → repeat `delete` | `getStream` returns byte-identical buffer; `listPrefix("cocktails/")` returns only cocktail key with accurate `sizeBytes` & `lastModified`; after `delete`, `getStream` returns `null`; repeat `delete` resolves cleanly without error (`STR-004`, `ADR-003`). |
| `T12` | `LocalFsMediaBlobStore` and `R2MediaBlobStore` key-safety & mocked S3 assertions | Path traversal (`../x`, `/etc/passwd`) and non-WebP keys throw `InvalidMediaKeyError`; mocked S3 `PutObjectCommand` asserts zero `ACL` property, `GetObjectCommand` `NoSuchKey` returns `null`, `DeleteObjectCommand` `NoSuchKey` succeeds, and `ListObjectsV2Command` follows `NextContinuationToken` across 2 pages (`STR-004`, `ADR-003`). |
| `T13` | Apply the `STR-004` `media_deletion_outbox` migration to a fresh PostgreSQL 16 DB; insert row, attempt duplicate `object_key`, attempt negative `attempts = -1` | Table & `idx_media_deletion_outbox_next_retry_at` exist; duplicate `object_key` hits `UNIQUE` constraint (`ON CONFLICT (object_key) DO NOTHING` keeps 1 row); `attempts = -1` fails `CHECK` constraint (`STR-004`). |
| `T14` | Seed `user_sessions` (2 active, 1 already revoked with `T0`), then run `homebar auth signout-all-cohosts --json` twice | Run 1 exits `0`, returns `revokedCount: 2`, outputs `COHOST_SESSION_GENERATION` bump guidance; DB has `0` rows with `revoked_at IS NULL` and pre-revoked row retains `T0`; Run 2 exits `0` with `revokedCount: 0` (`STR-005`, `ADR-002`, `REV-009 [D2]`). |
| `T15` | Seed `api_tokens` (2 active, 1 expired-unrevoked, 1 already revoked with `revoked_reason = 'individual'`), then run `homebar auth revoke-all-api-tokens --json` twice; also run `homebar auth create-token` | Run 1 exits `0`, returns `revokedCount: 3`, sets `revoked_reason = 'cli_revoke_all'` on the 3 previously unrevoked rows while preserving `'individual'` on the 4th, outputs `API_TOKEN_GENERATION` guidance, leaving `0` unrevoked tokens; Run 2 exits `0` with `revokedCount: 0`; `homebar auth create-token` exits `2` (`STR-005`, `ADR-002`, `REV-009 [D2]`). |
| `T16` | Seed all 18 canonical tables (including Co-Host & Bar Guest `verified_email` addresses like `cohost@example.com`, `guest@example.com`, `guest_access_policy` House Code hash/ciphertext, `user_sessions`, `display_pairing_codes`, `promotion_display_sessions`, `api_tokens`, `rate_limit_buckets`, `idempotency_keys`, `media_deletion_outbox`, a `review_hides` row moderated by an `api_token` with non-null `hidden_by_api_token_id`, plus WebP files in `LOCAL_MEDIA_DIR/cocktails/` and `avatars/`, and a Review comment containing `friend@example.org` and the words `api_tokens verified_email`), then run `scripts/backup-raw.sh` while a concurrent session inserts a new `user_profiles` row and its Review | Exits `0`; creates `0600` `.tar.gz` archive containing `sql/01-user-profiles.sql`, `sql/02-domain-tables.sql`, `sql/03-review-hides.sql`, `sql/restore.sql`, `media/cocktails/...`, `media/avatars/...`, and valid `CHECKSUMS.sha256` (`sha256sum -c` passes 100%). The `COPY` headers name only the 10 restorable tables (**`0` of the 8 excluded tables**), `user_profiles` has no `verified_email` column, the seeded `verified_email` values (`cohost@example.com`, `guest@example.com`) appear nowhere, the user-written comment is preserved verbatim, and there are **`0` occurrences of the `api_tokens.id` UUID** (`STR-005`, `ADR-001`, `CTR-007`, `REV-009 [D2]`). |
| `T17` | Create a brand-new empty PostgreSQL 16 database (`homebar_restore_test`), run schema migrations, extract the `T16` archive, and from the archive root execute exactly `psql "$RESTORE_DB_URL" --set ON_ERROR_STOP=1 -f sql/restore.sql` | Exits `0` with zero SQL or FK errors (including the `api_token`-moderated `review_hides` row with `hidden_by_api_token_id IS NULL` and `hidden_by_actor_type = 'api_token'`); all 10 portable tables (`user_profiles` + 9 domain tables) match the snapshot's row counts (the concurrent profile and its Review are both present or both absent) and FK joins 100%; every restored `user_profiles.verified_email` is `NULL` while `google_sub` is preserved intact; all 8 excluded tables have `0` rows (`STR-005`, `ADR-001`, `DOM-005`, `REV-009 [D2]`). |
| `T18` | *(Runs after `STR-007`.)* On the freshly restored database from `T17` (where `guest_access_policy` has `0` rows), invoke the idempotent `GuestAccessPolicy` startup bootstrap twice (`INSERT ... ON CONFLICT (id) DO NOTHING`) | First run seeds singleton `id = 1`, `access_epoch = 1`, `rotated_by_actor_type = 'bootstrap'`, and an 8-char unambiguous CSPRNG House Code (`XXXX-XXXX`, excluding `0, O, 1, I, L`); second run is a no-op preserving `access_epoch = 1` and the exact same House Code hash/ciphertext (`STR-007`, `STR-005`, `DOM-002`, `REV-009 [D2]`). |

## Non-Functional & Edge Checks
- **Container Memory & Process Budget (`ADR-001`, `NFR-004`):** Built container boots and serves `/api/health` cleanly under `docker run --memory=512m` with `NODE_OPTIONS="--max-old-space-size=384"` and runs as non-root `USER nextjs`.
- **Private Backup File Permissions (`NFR-004`):** `scripts/backup-raw.sh` enforces `umask 077`; created `.tar.gz` file mode equals `0600` (not group- or world-readable) and cleans up temporary staging directories on both success and forced error exits.
- **Zero Secret Leakage in Stdout/Stderr/Responses (`NFR-001`):** Env failure diagnostics, `/api/health` degraded responses, `toErrorResponse` 500s, `homebar` CLI output, and `scripts/backup-raw.sh` logs contain `0` occurrences of `DATABASE_URL` passwords, `APP_SIGNING_SECRET`, `S3_SECRET_ACCESS_KEY`, or email addresses.
- **Mobile Root Shell Baseline (`NFR-002`):** Root layout verified at `360px` viewport width with zero horizontal overflow (`scrollWidth <= 360`).

## Pass Criteria
- `npm run typecheck`, `npm run lint`, and `npm run build` exit `0` in `home-bar-app`.
- `100%` of cases `T1` through `T18` pass with `0` failing assertions, and `0` skipped once `STR-007` has landed (`T18` is the only permitted earlier skip), across Vitest unit, Vitest PostgreSQL 16 integration, Docker container probes, CLI revocation runs, and `scripts/backup-raw.sh` backup-and-restore round-trip runs.
- `0` `verified_email` values, `0` excluded secret tables, and `0` `api_tokens` IDs/hashes appear anywhere in the generated raw backup archive, and fresh-DB restore + idempotent `GuestAccessPolicy` bootstrap complete with exit code `0`.
