---
id: VER-003
type: ver
title: "Gated Media Pipeline, Delivery, and Portable Export Verification"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# VER-003: Gated Media Pipeline, Delivery, and Portable Export Verification

## Purpose

Deterministic automated verification harness for `EPC-003` (`STR-013`–`STR-017`), satisfying the media-pipeline, gated-delivery, and portable-export clauses of **`REV-009 [D5]`** alongside `NFR-001`–`NFR-004` and `ADR-001`–`ADR-004`. Proves:

1. `libheif` HEIC/HEIF + JPEG/PNG/WebP decoding, `<= 10 MB` streaming cap, magic-byte rejection, `40 MP` / `10,000 px` decompression-bomb guards, EXIF `Orientation` rotation, sRGB conversion, 100% EXIF/GPS/IPTC/XMP stripping, `<= 150 KB` / `<= 300 KB` / `<= 600 KB` adaptive WebP budgets, `max 2` `sharp` semaphore `503` + `Retry-After: 5` backpressure, and partial-upload rollback (`STR-013`).
2. SSRF-safe, non-throwing, out-of-transaction Google avatar ingestion (`^lh[3-6]\.googleusercontent\.com$`, private IP/DNS/redirect/timeout/`2 MB`/`4096×4096` rejection, `128×128` WebP `<= 25 KB`, SHA-256 deduplication) (`STR-014`).
3. Transactional `media_deletion_outbox` enqueue/rollback durability, post-commit `triggerOutboxDrain()`, exponential-backoff retry sweeper, and `24-hour`-grace orphan blob sweeper (`STR-015`).
4. Same-origin gated media streaming with auth-before-`ETag` `304`, `DISPLAY_SESSION` scope-before-`404`, route-aware multi-cookie precedence (including stale-cookie and `BAR_GUEST_AUTH_LOCKED` fall-through to `hb_display`), `Cache-Control: private, max-age=900, must-revalidate`, and zero-buffer streaming (`STR-016`).
5. `COHOST_BROWSER`-only single-pass streaming `.tar.gz` backup export verifying final-member `manifest.json` (`home-bar-export/v1`) SHA-256 checksums, `googleSub` + `reviewHides[]` fidelity, `0` emails/secrets, `API_TOKEN` `403` hard ban, CSRF `400`, `max 1` concurrency `503` + `Retry-After: 30`, `2/15m` `429`, clean mid-stream abort, and `360px`+ Co-Host Export UI (`STR-017`).

## Harness & Execution Command

Tests run inside `home-bar-app` using **Vitest** (`unit` and `integration` projects from `STR-001`; integration suites use PostgreSQL 16 `postgres_test` and the `LocalFs` `MediaBlobStore`) and **Playwright** (for the `360px` Co-Host Export UI):

```bash
# Repo: home-bar-app
# 1. Start the disposable test database and set the full test environment
docker compose up -d --wait postgres_test
export TEST_DATABASE_URL="postgresql://homebar:homebar@127.0.0.1:5433/homebar_test"
export DATABASE_URL="$TEST_DATABASE_URL"
export APP_ENV=test
export APP_ORIGIN="http://127.0.0.1:3000"
export APP_SIGNING_SECRET="0000000000000000000000000000000000000000000000000000000000000001"
export GOOGLE_CLIENT_ID="test-client-id"
export GOOGLE_CLIENT_SECRET="test-client-secret"
export COHOST_ALLOWLIST="cohost@example.com"
export COHOST_SESSION_GENERATION=1 API_TOKEN_GENERATION=1
export MEDIA_STORE_MODE=local LOCAL_MEDIA_DIR="$(mktemp -d)"
export TRUSTED_PROXY_IP_HEADER=x-forwarded-for
DATABASE_URL="$TEST_DATABASE_URL" npm run db:migrate

# 2. Host unit suites: JPEG/PNG/WebP photo pipeline (T1 non-HEIC + T2-T8) and SSRF avatar ingest (T9-T13)
npm run test -- tests/media/photo-pipeline.test.ts tests/media/avatar-ingest.test.ts

# 3. PostgreSQL 16 + LocalFs integration suites
DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/media/outbox-and-orphan-sweeper.integration.test.ts tests/media/media-streaming.integration.test.ts tests/media/portable-export.integration.test.ts

# 4. Playwright 360px Co-Host Export UI
DATABASE_URL="$TEST_DATABASE_URL" npx playwright test --project=mobile-360 tests/media/export-ui.e2e.spec.ts

# 5. In-container HEIC: HEIC part of T1 in the builder stage (dev dependencies + libvips/libheif)
docker build --target builder -t home-bar-app:ver003-builder .
docker run --rm home-bar-app:ver003-builder npx vitest run tests/media/heic-decode.test.ts

# 6. In-container HEIC: the production image must boot (startup runs assertLibheifAvailable())
docker build -t home-bar-app:ver003 .
docker run -d --name ver003-probe -p 3900:3000 --add-host=host.docker.internal:host-gateway \
  -e DATABASE_URL="postgresql://homebar:homebar@host.docker.internal:5433/homebar_test" \
  -e APP_ENV=test -e APP_ORIGIN -e APP_SIGNING_SECRET -e GOOGLE_CLIENT_ID -e GOOGLE_CLIENT_SECRET \
  -e COHOST_ALLOWLIST -e COHOST_SESSION_GENERATION -e API_TOKEN_GENERATION \
  -e MEDIA_STORE_MODE -e ALLOW_LOCAL_MEDIA_IN_PROD=true -e LOCAL_MEDIA_DIR=/tmp/media \
  -e TRUSTED_PROXY_IP_HEADER home-bar-app:ver003
curl -fsS --retry 30 --retry-delay 1 --retry-all-errors http://127.0.0.1:3900/api/health | grep '"libheif":"ok"'
docker rm -f ver003-probe
```

**Server, sessions, quota isolation, and HEIC scope:** `T26` relies on `STR-001`'s Playwright `webServer`, which builds and starts the production standalone server against `postgres_test` using the exported `APP_SIGNING_SECRET`, `COHOST_ALLOWLIST`, and `LOCAL_MEDIA_DIR`. A helper in `tests/media/support/` seeds a Co-Host `UserProfile` and session row in `postgres_test` and sets the `hb_identity` cookie on the browser context. Each case in `portable-export.integration.test.ts` (`T22`–`T25`) seeds its own distinct Co-Host `userProfileId` so the `2 / 15m` `admin_export` quota never leaks across cases. The HEIC portion of `T1` lives in `tests/media/heic-decode.test.ts` and runs exclusively in step 5 inside the `builder` container (prebuilt host `sharp` binaries lack the HEIC decoder); `photo-pipeline.test.ts` covers JPEG/PNG/WebP and `T2`–`T8` on the host with zero skips.

**Test Suites Owned by `VER-003`:**

- `home-bar-app:tests/media/photo-pipeline.test.ts` (`T1` JPEG/PNG/WebP + `T2`–`T8`)
- `home-bar-app:tests/media/heic-decode.test.ts` (`T1` HEIC/HEIF + `assertLibheifAvailable()`, container Step 5)
- `home-bar-app:tests/media/avatar-ingest.test.ts` (`T9`–`T13`)
- `home-bar-app:tests/media/outbox-and-orphan-sweeper.integration.test.ts` (`T14`–`T16`, `T27`–`T29`)
- `home-bar-app:tests/media/media-streaming.integration.test.ts` (`T17`–`T21`)
- `home-bar-app:tests/media/portable-export.integration.test.ts` (`T22`–`T25`)
- `home-bar-app:tests/media/export-ui.e2e.spec.ts` (`T26`)

## Test Matrix / Golden I/O

| Case ID | Input / Precondition | Expected Output / State |
| :--- | :--- | :--- |
| `T1` | Valid `libheif` HEIC (`ftyp` `heic`/`mif1`), JPEG, PNG, and still WebP cocktail photos (`3000 × 2000`) passed to `processAndUploadCocktailPhoto` + `assertLibheifAvailable()` | `assertLibheifAvailable()` resolves; all 4 inputs produce 3 WebP blobs at `cocktails/{cocktailId}/{photoId}/{thumb,detail,display}.webp` with `mimeType: "image/webp"`, bounding boxes `<= 640`, `<= 1200`, `<= 2048`, and relative URLs `/api/v1/media/cocktails/{photoId}/{variant}`; zero raw original stored. |
| `T2` | `Readable` stream yielding `10,485,761` bytes (`10 MB + 1 B`) and empty `0`-byte stream | `> 10 MB` destroys stream immediately and throws `413 PAYLOAD_TOO_LARGE` (`retryable: false`); `0`-byte throws `422 VALIDATION_ERROR`; zero blobs written. |
| `T3` | Disallowed inputs: SVG (`<svg>`), GIF89a, animated WebP (`VP8X` animation bit), APNG (`acTL`), PDF (`%PDF-`), TIFF, BMP, AVIF (`ftyp` major brand `avif`, compatible `mif1`; and an `avis` sequence), and `.jpg`-named PDF bytes | Every input rejected by magic-byte/frame inspection with `415 UNSUPPORTED_MEDIA_TYPE` (`retryable: false`); zero blobs written. |
| `T4` | Truncated/corrupt JPEG stream, `10,001 × 100` edge bomb, and `6500 × 6500` (`42.25 MP`) decompression bomb | Every input rejected with `422 VALIDATION_ERROR` (`retryable: false`); zero OOM; zero blobs written; semaphore slot released. |
| `T5` | Portrait JPEG with EXIF `Orientation=6`, embedded GPS coordinates, IPTC/XMP tags, and Apple Display P3 ICC profile; plus small `400 × 300` PNG | EXIF `Orientation=6` rotates upright (output width/height swapped), color space converts to `srgb`, `sharp(out).metadata()` confirms `exif === undefined`, `xmp === undefined`, `iptc === undefined`, and `0` GPS byte signatures in all 3 variants; `400 × 300` PNG is not upscaled (`width: 400, height: 300` across all 3 variants). |
| `T6` | High-detail `4000 × 3000` test photograph requiring adaptive quality step-down | Encoded derivatives satisfy `thumb <= 153,600 B` (`150 KB`), `detail <= 307,200 B` (`300 KB`), and `display <= 614,400 B` (`600 KB`) within quality floors `[65, 72, 70]`. |
| `T7` | 3 concurrent `processAndUploadCocktailPhoto` calls where calls 1 & 2 hold the `max 2` `sharp` semaphore for `> 3,100 ms`; repeat where call 1 finishes in `500 ms` | When both slots stay busy `> 3,000 ms`, call 3 throws `503 SERVICE_UNAVAILABLE` (`retryable: true`, `retryAfterSeconds: 5`); when slot frees at `500 ms`, call 3 proceeds and succeeds; active count returns to `0`. |
| `T8` | Mock `MediaBlobStore.put({ key, body, contentType })` succeeds on `thumb` & `detail` then throws on `display` (asserting `contentType: "image/webp"` on every call); separate test calls `rollbackUploadedPhotoKeys([k1, k2, k3])` | Partial failure deletes `thumb.webp` and `detail.webp` before throwing `503 SERVICE_UNAVAILABLE` (`retryable: true`); `rollbackUploadedPhotoKeys` deletes all 3 keys best-effort without throwing even if one delete rejects. |
| `T9` | Valid `https://lh3.googleusercontent.com/a/test` JPEG/PNG/WebP (with EXIF) passed to `ingestGoogleAvatar`; repeat call with `existingAvatarHash16` matching output | All network I/O uses an injected `httpsTransport(pinnedIp, servername, url, signal)`. First call writes, via one `put({ key, body, contentType: "image/webp" })`, a `128 × 128` stripped sRGB WebP (`<= 25,600 B` / `25 KB`) at `avatars/{userId}/{avatarHash16}.webp` and returns 16-char lowercase hex `avatarHash16`; second call skips `blobStore.put` (`putCount` unchanged) and returns identical `{ avatarHash16 }`; zero DB queries executed. |
| `T10` | SSRF URL rejections: `http://lh3.googleusercontent.com/x`, `:8443`, `user@lh3.googleusercontent.com/x`, `lh2.googleusercontent.com`, `lh3.googleusercontent.com.evil.test`, `https://169.254.169.254/latest` | Zero outbound socket connections; each call logs warning and returns `{ avatarHash16: null }` without throwing. |
| `T11` | Allowlisted `lh4.googleusercontent.com` resolving via injected `dnsLookup` to `127.0.0.1`, `10.0.0.1`, `172.16.0.1`, `192.168.1.1`, `169.254.169.254`, `::1`, `fc00::1`, `::ffff:127.0.0.1`, `64:ff9b::a00:1`, or `2002:0a00:0001::1` | `isBlockedIpAddress` rejects every address before TCP connect; returns `{ avatarHash16: null }` without throwing. |
| `T12` | `302` redirect to valid `https://lh5.googleusercontent.com/...` (1 hop) vs. `302` to `https://evil.test/...` vs. chained 2-hop `302 -> 302` | Valid 1-hop redirect succeeds and returns `{ avatarHash16 }`; disallowed redirect and 2nd hop both abort and return `{ avatarHash16: null }`. |
| `T13` | Avatar fetch stalling `> 2s` connect, `> 5s` total, streaming `2,097,153 B` (`> 2 MB`), returning SVG bytes, returning `5000 × 5000` PNG, or both `sharp` slots held `> 3,000 ms` | Every case aborts cleanly, writes zero blobs, and returns `{ avatarHash16: null }` without throwing. |
| `T14` | `enqueueMediaDeletions(tx, [k1, k2, k1])` (`cocktails/` keys) inside rolled-back tx vs. committed tx, followed by `triggerOutboxDrain()` | Rolled-back tx leaves `0` rows in `media_deletion_outbox`; committed tx inserts 2 deduplicated rows; `triggerOutboxDrain()` deletes both blobs from `LocalFs` and clears both rows (`0` rows left). |
| `T15` | `MediaBlobStore.delete` fails on attempt 0 (`503` simulated), then succeeds after clock advances `>= 30s` | Attempt 0 retains row with `attempts = 1`, non-null `last_error`, `next_retry_at = now + 30s`; drain at `now + 10s` skips row; drain at `now + 31s` deletes blob and removes outbox row. |
| `T16` | `LocalFs` bucket contains: (A) referenced `cocktails/...` blob aged `48h`, (B) unreferenced `cocktails/...` blob aged `12h` (`< 24h`), (C) unreferenced `cocktails/...` blob aged `25h`, (D) unreferenced `avatars/...` blob aged `30h` | `reconcileOrphanMediaBlobs()` keeps (A) (`referenced: 1`) and (B) (`skippedGraceWindow: 1`), and deletes (C) and (D) (`orphansDeleted: 2`). |
| `T17` | `GET /api/v1/media/cocktails/{photoId}/display` and `/avatars/{userId}/{hash}` with matching `If-None-Match` sent by: unauthenticated caller, epoch-revoked `hb_guest_pass`, revoked `API_TOKEN`, and revoked `hb_display` | Auth-before-`ETag`: ALL 4 return `401` JSON (`Cache-Control: no-store`, `X-Robots-Tag: noindex, nofollow`), NEVER `304 Not Modified`, zero R2 reads; revoked `hb_display` returns `401 DISPLAY_SESSION_REVOKED` + `Set-Cookie: hb_display=; Max-Age=0`. |
| `T18` | Active `DISPLAY_SESSION` (`hb_display`) requests: `thumb` variant, `detail` variant, non-Hero `display` photo, un-Makeable Cocktail Hero `display`, excluded Cocktail Hero `display`, nonexistent `photoId`, non-High-Rater avatar, and High-Rater avatar on excluded Cocktail | Scope-before-`404`: ALL 8 return `403 FORBIDDEN_SCOPE` JSON (`Cache-Control: no-store`), preserve `hb_display` (no clear cookie), zero R2 reads. Eligible Hero `display` and eligible High-Rater avatar return `200 OK` WebP. |
| `T19` | Revoked or 30d-idle `hb_display` (`COALESCE(last_check_in_at, created_at) > 30d`) requests `thumb` variant or nonexistent `photoId` | Auth-before-scope: returns `401 DISPLAY_SESSION_REVOKED` or `401 DISPLAY_SESSION_EXPIRED` (clearing `hb_display`) BEFORE `403 FORBIDDEN_SCOPE`. |
| `T20` | Multi-cookie precedence (`REV-009 [G1]`): (A) valid `COHOST_BROWSER` + active `hb_display` requesting `thumb` and hidden-Review author avatar; (B) epoch-revoked `hb_guest_pass` + active `hb_display` requesting eligible Hero `display`; (C) `BAR_GUEST_AUTH_LOCKED` + active `hb_display` requesting eligible Hero `display` | (A) Resolves as `COHOST_BROWSER` → `200 OK` on both; (B) clears stale `hb_guest_pass` (`Max-Age=0`) and falls through to `hb_display` → `200 OK`; (C) falls through to `hb_display` → `200 OK` (tablet survives House Code rotation). |
| `T21` | `GUEST_PASS` and `API_TOKEN (read)` requesting: (A) avatar of author with `0` visible Reviews (only hidden Review) vs. `COHOST_BROWSER` / `API_TOKEN (admin)`; (B) valid Cocktail Photo without `If-None-Match` vs. with matching `If-None-Match` | (A) `GUEST_PASS` & `API_TOKEN (read)` receive `404 NOT_FOUND`; `COHOST_BROWSER` & `API_TOKEN (admin)` receive `200 OK`. (B) First request returns `200 OK` WebP with `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `ETag: "c-{photoId}-{variant}"`, `X-Content-Type-Options: nosniff`, `X-Robots-Tag: noindex, nofollow`; matching `If-None-Match` returns `304 Not Modified` with `0` `MediaBlobStore.getStream` calls. |
| `T22` | `COHOST_BROWSER` calls `POST /api/v1/admin/export` on seeded DB containing Co-Host (`verified_email` set), Guest with `DeletedWithRetainedHide` tombstone, hidden Review (`hidden_by_api_token_id` set), visible Review, Cocktails with photos, ingredients/bottles, Promotion settings/overrides, active House Code, active Display Session, and active API Token | Returns `200 OK` (`Content-Type: application/gzip`, `Cache-Control: no-store`, `X-RateLimit-Limit: 2`, `X-RateLimit-Remaining: 1`). Tar entry list confirms `data.json` is first, `media/**` middle, and `manifest.json` is **strictly final**. `manifest.json` has `schemaVersion: "home-bar-export/v1"`, exact counts, and every SHA-256 matches extracted files byte-for-byte. `data.json` preserves `userProfiles[].googleSub` and `reviewHides[]` (including orphaned tombstone). Full-archive text/JSON scan confirms **`0`** occurrences of any email (`verifiedEmail`), House Code plaintext/hash, OAuth token, `hb_tok_`, `hiddenByApiTokenId`, session token, or Pairing Code. |
| `T23` | `POST /api/v1/admin/export` called by: `API_TOKEN (admin)`, `COHOST_BROWSER` with mismatched `Origin` header, `GUEST_PASS`, and sole active `hb_display` | `API_TOKEN (admin)` → `403 API_TOKEN_ACTION_FORBIDDEN` (`ADMIN_EXPORT_REQUIRES_COHOST_BROWSER`); CSRF mismatch → `400 BAD_REQUEST` (`csrf_origin_mismatch`); `GUEST_PASS` → `403 FORBIDDEN_COHOST_REQUIRED`; active `hb_display` → `403 FORBIDDEN_SCOPE` (cookie preserved). |
| `T24` | Overlapping 2nd `POST /api/v1/admin/export` while 1st export streams; then 2nd and 3rd sequential exports within 15 minutes | Overlapping call returns `503 SERVICE_UNAVAILABLE` (`Retry-After: 30`) without aborting export 1 or decrementing quota; sequential export 2 returns `200 OK` (`X-RateLimit-Remaining: 0`); sequential export 3 returns `429 RATE_LIMITED` (`Retry-After > 0`, `X-RateLimit-Remaining: 0`). |
| `T25` | Mock `MediaBlobStore.getStream` throws error on the 2nd media file mid-export | Response stream terminates with error before `manifest.json` or gzip trailer (gunzip / `tar -tzf` fails with unexpected EOF/error); `max 1` export lock is released so a subsequent retry succeeds (`200 OK`). |
| `T26` | Playwright renders `/admin/export` at `360 × 800` viewport as `COHOST_BROWSER`, clicks `"Download Portable Backup (.tar.gz)"` twice rapidly while response is throttled, then tests `429` / `503` error display | `document.documentElement.scrollWidth <= 360` (zero horizontal scroll); private-backup warning is visible; button locks `disabled` on first click (`1` `POST` issued); download completes with `.tar.gz` filename; simulated `429`/`503` surfaces retryable message cleanly and re-enables button. |
| `T27` | (a) `enqueueMediaDeletions` twice for the same pending key in two committed transactions; (b) avatar A → B (A enqueued, delete failing and backing off) → A current again, then drain; (c) avatar row whose key is unreferenced but whose blob `lastModified` is `< 10 min` old | (a) No `23505`; one row. (b) Blob A still exists and its outbox row is removed. (c) Blob kept, `next_retry_at = now + 10 min`; a drain after that deletes it. |
| `T28` | Run the instrumentation startup sequence with spies, then emit `SIGTERM` | `startOutboxRetrySweeper` (`60s`) and `startOrphanMediaSweeper` (`6h`, `24h` grace) are both registered and started; shutdown cancels both timers. |
| `T29` | `reconcileOrphanMediaBlobs` with unreferenced blobs aged `48h` and a `getReferencedKeys` that rejects | The sweep rejects (the scheduled loop logs and continues); `0` `delete` calls; every blob remains. |

## Non-Functional & Edge Checks

- **Memory Flatness (`ADR-001` `512 MB` Budget):** Stream a synthetic export fixture of `150` incompressible WebP derivatives (`~60 MB` total) in `portable-export.integration.test.ts`, discarding each response chunk. Sample `process.memoryUsage()` on every chunk and every `10 ms`, and compare the **peak** against the pre-request baseline: `heapUsed`, `external`, and `arrayBuffers` deltas each `< 40 MB` and `rss` delta `< 100 MB`. `Buffer` contents live outside the V8 heap, so `heapUsed` alone proves nothing.
- **Zero Public Exposure (`NFR-001`):** Assert every response across `T17`–`T25` emits `X-Robots-Tag: noindex, nofollow` and `X-Request-Id`, and zero responses ever leak Cloudflare R2 hostnames, raw `googleusercontent.com` URLs, or email addresses.
- **OpenAPI 3.1 Single-Owner Boundary (`CTR-007`, `REV-008 [B1]`):** Assert `GET /api/v1/openapi.json` includes `GET /api/v1/media/cocktails/{photoId}/{variant}`, `GET /api/v1/media/avatars/{userId}/{avatarHash16}`, and `POST /api/v1/admin/export` registered by `EPC-003` with zero duplicate registration of `/api/v1/cocktails/{cocktailId}/photos*`.

## Pass Criteria

- **100% of test cases (`T1`–`T29`) pass** across Vitest unit/integration runs and Playwright `360px` UI verification with `0` failures, `0` skipped tests, and `0` unhandled promise rejections.
- **HEIC passes in the container:** harness steps 5 (`heic-decode.test.ts`) and 6 (production image boots and `/api/health` reports `libheif: "ok"`) both succeed on `node:22-trixie-slim` *(also confirm `sample.heic` end-to-end through the `STR-013` pipeline on a fresh image build per `STR-013` review `COR-N4`)*.
- **Archive integrity & zero-leakage assertions pass:** Independent `tar -tzf` / gunzip extraction verifies final-member `manifest.json` SHA-256 checksums match `100%` of archive members and `0` emails, secrets, tokens, or `hiddenByApiTokenId` values appear anywhere in the backup.
- **Memory growth & concurrency bounds pass:** Single-pass streaming export keeps the peak memory deltas above, `max 2` `sharp` semaphore returns `503` + `Retry-After: 5` under saturation, and `max 1` export lock returns `503` + `Retry-After: 30` without corrupting the active export.
