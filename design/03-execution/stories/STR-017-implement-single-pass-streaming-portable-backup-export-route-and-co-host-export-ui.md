---
id: STR-017
type: str
title: "Implement Single-Pass Streaming Portable Backup Export Route and Co-Host Export UI"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# STR-017: Implement Single-Pass Streaming Portable Backup Export Route and Co-Host Export UI

## Goal

Implement the `COHOST_BROWSER`-only single-pass streaming `.tar.gz` portable household backup service (`src/modules/media/export-service.ts`), the `POST /api/v1/admin/export` Route Handler, and the responsive (`360px`+) Co-Host Backup Export admin page with explicit private-backup warnings and duplicate-click protection.

## Scope

**In Scope:**

- `COHOST_BROWSER`-only authentication (`hb_identity` + per-request `COHOST_ALLOWLIST` + `Origin`/`Referer` CSRF verification failing with `400 BAD_REQUEST` `csrf_origin_mismatch`), explicitly rejecting **any `API Token` (including `admin`)** with `403 API_TOKEN_ACTION_FORBIDDEN` (`details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`).
- Per-Co-Host rate limiting (`<= 2 exports / 15 min` emitting `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`, and `Retry-After` on `429`) through `STR-009`'s single `admin_export` store, and a per-instance **`max 1` concurrent export lock** rejecting overlapping requests with `503 SERVICE_UNAVAILABLE` + `Retry-After: 30` without interrupting the active stream or consuming the rejected caller's quota.
- Snapshot read across allowlisted in-process projections from `CTR-002` (`getUserProfilesForExport`), `CTR-003` (`getCatalogExportProjection`), `CTR-005` (`getReviewsExportProjection`), and `CTR-006` (`getPromotionExportProjection`) inside one `REPEATABLE READ READ ONLY` transaction released before media streaming begins.
- Single-pass streaming `.tar.gz` assembly (`tar-stream` + `zlib.createGzip()`) emitting `data.json`, then `media/cocktails/...`, then `media/avatars/...` (hashed on the fly with zero full-archive RAM buffering inside `512 MB`), and writing `manifest.json` (`schemaVersion: "home-bar-export/v1"`, UTC timestamp, entity counts, SHA-256 checksums) as the **final** member.
- Strict exclusion of all emails (`verifiedEmail`), House Code secrets/epochs, OAuth tokens, active sessions, Pairing Codes, Display Sessions, API Token secrets/hashes, `hiddenByApiTokenId`, and operational tables while preserving `userProfiles[].googleSub` and `reviewHides[]` (including `DeletedWithRetainedHide` tombstones) for safe restore binding.
- Clean mid-stream error abort (destroying tar/gzip streams before gzip trailer/EOF so clients detect truncation rather than accepting a silently corrupt backup) and OpenAPI 3.1 registration.
- Responsive (`360px`+ zero horizontal scroll) Co-Host Export admin UI (`src/app/(admin)/admin/export/page.tsx`) displaying the `NFR-004` private-backup warning, locking duplicate clicks while streaming, saving the downloaded `.tar.gz` filename, and surfacing `429`/`503`/stream errors cleanly.

**Out of Scope:**

- Secondary offline operator CLI script `scripts/backup-raw.sh` (owned by `STR-005` in `EPC-001`).
- Backup restore / import CLI implementation (future operational story outside MVP `CTR-007`).
- Implementing the underlying sibling export projection functions (`CTR-002` in `EPC-002`, `CTR-003` in `EPC-004`, `CTR-005` in `EPC-005`, `CTR-006` in `EPC-006`); `STR-017` consumes their exact typed interfaces.

## Story Dependencies

`STR-003` (errors, OpenAPI manifest), `STR-004`, `STR-007` (`CTR-002` `getUserProfilesForExport`), `STR-009` (`authenticateRequest`, `authenticatePage`, `peekLruQuota`/`consumeLruQuota`), `STR-013`, `STR-014`, `STR-019` (`CTR-003`), `STR-026` (`CTR-005`), `STR-030` (`CTR-006`). This story lands after all of them.

## Target Files / Modules

- `home-bar-app:src/modules/media/export-service.ts` — Concurrency lock (`max 1`), consistent projection snapshot reader, allowlisted `data.json` builder, and single-pass streaming `.tar.gz` generator (`createPortableBackupExportStream`).
- `home-bar-app:src/app/api/v1/admin/export/route.ts` — Next.js App Router `POST` handler + OpenAPI 3.1 route registration.
- `home-bar-app:src/app/(admin)/admin/export/page.tsx` — Co-Host Backup Export admin page (`360px`+ mobile-first, private-backup warning, duplicate-click lock, error feedback).
- `home-bar-app:src/lib/openapi/manifest.ts` — Append the export route registration.

## Implementation Details

1. **Authorization, CSRF & Hard-Ban Policy (`CTR-007`, `CTR-002`, `REV-009 [G1]`, `[G3]`):**
   - `POST /api/v1/admin/export` invokes `authenticateRequest(req, routePolicy)`:
     ```ts
     const EXPORT_ROUTE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER"],
       hardBanReason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER",
       isPromotionRoute: false,
       isCoHostOnly: true,
       isCheckIn: false,
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - Exact credential outcomes:
     - **Any `API Token` (`read`, `write`, or `admin`):** **`403 API_TOKEN_ACTION_FORBIDDEN`** (`details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`).
     - **Cookie CSRF `Origin`/`Referer` mismatch:** **`400 BAD_REQUEST`** (`details: { reason: "csrf_origin_mismatch" }`; never `403 FORBIDDEN_SCOPE`).
     - **Non-allowlisted Google user (including `BAR_GUEST_AUTH_LOCKED`) or `GUEST_PASS`:** **`403 FORBIDDEN_COHOST_REQUIRED`** (from `isCoHostOnly: true`).
     - **Sole `hb_display`:** auth-before-scope → `401 DISPLAY_SESSION_*` (clears `hb_display`) if invalid/revoked/`> 30d` idle, else **`403 FORBIDDEN_SCOPE`** (preserves `hb_display`, never wipes).
     - **Coexisting valid `COHOST_BROWSER` + `hb_display`:** `COHOST_BROWSER` wins (`isPromotionRoute: false`) and export succeeds.
     - **Unauthenticated or expired Co-Host session:** `401 AUTH_REQUIRED` or `401 COHOST_SESSION_EXPIRED`.

2. **Rate-Limit (`<= 2 / 15 min`) & Concurrency Lock (`max 1`) Ordering (`CMP-005`, `CTR-007`):**
   - Maintain a module-scoped in-process `exportInProgress: boolean` lock (`max 1` concurrent stream per server instance). The `2 / 900s` quota lives only in `STR-009`'s `src/modules/access/rate-limit.ts` (`admin_export`, keyed by `userProfileId`); this story creates no bucket of its own and leaves `rateLimitBucket` unset.
   - **Exact evaluation order (after `COHOST_BROWSER` auth & CSRF pass):**
     1. `peekLruQuota("admin_export", userProfileId)` (no consumption): if remaining `=== 0`, return **`429 RATE_LIMITED`** (`retryable: true`, `Retry-After: <secondsUntilReset>`, `X-RateLimit-Limit: 2`, `X-RateLimit-Remaining: 0`, `X-RateLimit-Reset: <unixSeconds>`, `details: { retryAfterSeconds, bucket: "admin_export" }`).
     2. Check `exportInProgress`: if `true`, return **`503 SERVICE_UNAVAILABLE`** (`retryable: true`, `Retry-After: 30`, `Cache-Control: no-store`, `details: { reason: "export_already_in_progress" }`) **without** consuming the caller's `2 / 15m` quota and without disturbing the active stream.
     3. Acquire `exportInProgress = true`, then `consumeLruQuota("admin_export", userProfileId)`, capturing `{ limit: 2, remaining, resetUnixSeconds }` for response headers. Steps 1–3 run synchronously with no `await` between them.
   - **Failed exports consume quota (intentional).** A DB snapshot failure or mid-stream abort after step 3 is not refunded, so a failing export cannot be retried without limit to amplify DB and R2 load. Two failures lock that Co-Host out for up to `15 minutes`.
   - Always release `exportInProgress = false` in a `finally` block upon stream completion, mid-stream error, DB pre-stream error, or `req.signal` client abort.

3. **Consistent Snapshot & Strict Allowlisted `data.json` Schema (`CTR-007`, `NFR-001`, `NFR-004`):**
   - Execute all four in-process export projections inside a single PostgreSQL `REPEATABLE READ READ ONLY` transaction (so foreign keys across `userProfiles`, `cocktails`, `cocktailPhotos`, `reviews`, `reviewHides`, and `promotionCocktailOverrides` come from one point-in-time snapshot) and commit/close the DB transaction **before** streaming any media blobs from R2:
     - `userProfiles` ← `CTR-002` `getUserProfilesForExport(tx)`: `{ id, googleSub, displayName, avatarHash16, createdAt, updatedAt }` (ordered `id ASC`; **never** `verifiedEmail`).
     - `{ canonicalIngredients, stockedBottles, cocktails, recipeItems, cocktailPhotos }` ← `CTR-003` `getCatalogExportProjection(tx)` (ordered deterministically: `id ASC`, `recipeItems` and `cocktailPhotos` by `cocktailId ASC, displayOrder ASC, id ASC`). Map each `cocktailPhotos[].variants.{thumb,detail,display}` to `{ path: "media/cocktails/${cocktailId}/${id}/${variant}.webp", width, height, byteSize }`.
     - `{ reviews, reviewHides }` ← `CTR-005` `getReviewsExportProjection(tx)` (includes both `visible` and `hidden` Reviews and both active and `DeletedWithRetainedHide` tombstones; `{ id, cocktailId, authorUserId, hiddenAt, hiddenByActorType, hiddenByUserId, reason }`; **never** `hiddenByApiTokenId`).
     - `{ promotionModeSettings, promotionCocktailOverrides }` ← `CTR-006` `getPromotionExportProjection(tx)` (overrides ordered by `overrideType ASC, pinOrder ASC NULLS LAST, cocktailId ASC`).
   - If the DB snapshot fails before headers are sent, release `exportInProgress` and return `503 SERVICE_UNAVAILABLE` JSON (`Cache-Control: no-store`).
   - Explicitly construct the `data.json` object using allowlisted field mappings—never spread raw Drizzle rows—guaranteeing `0` occurrences of `verifiedEmail`, House Code hashes/ciphertexts, Access Epoch keys, OAuth tokens, `user_sessions`, `display_pairing_codes`, `promotion_display_sessions`, `api_tokens`, `hiddenByApiTokenId`, `rate_limit_buckets`, `idempotency_keys`, `media_deletion_outbox`, or env vars.

4. **Single-Pass Streaming `.tar.gz` Assembly (`ADR-001` `512 MB` RAM Budget):**
   - Generate UTC timestamp `exportedAt = now.toISOString().replace(/\.\d{3}Z$/, "Z")` and filename `home-bar-backup-${exportedAt.replace(/:/g, "-")}.tar.gz`.
   - Create `tar-stream` `pack()` piped into `zlib.createGzip()` and expose as a Web `ReadableStream` (`Readable.toWeb(gzip)`) returned in `200 OK` with exact headers:
     - `Content-Type: application/gzip`
     - `Content-Disposition: attachment; filename="home-bar-backup-<utc>.tar.gz"`
     - `Cache-Control: no-store`
     - `Vary: Cookie`
     - `X-RateLimit-Limit: 2`, `X-RateLimit-Remaining: <0|1>`, `X-RateLimit-Reset: <unixSeconds>`
     - `X-Robots-Tag: noindex, nofollow`, `X-Request-Id: <requestId>`
   - Stream archive members sequentially in exact `CTR-007` order, tracking `checksums: Record<string, string>` and `mediaFiles = 0`:
     1. **`data.json`:** Encode UTF-8 buffer, compute SHA-256 hex digest, write `pack.entry({ name: "data.json", size: dataBuf.byteLength, mtime: now }, dataBuf)`, set `checksums["data.json"] = sha256`.
     2. **`media/cocktails/{cocktailId}/{photoId}/{variant}.webp`:** Iterate `cocktailPhotos` in deterministic order and variants `["thumb", "detail", "display"]`. For each derivative, call `const obj = await blobStore.getStream(key)`. If `obj === null`, throw an Error (`Missing media object: ${key}`). Stream `obj.stream` through a chunked `crypto.createHash("sha256")` pass-through directly into `pack.entry({ name: "media/" + key, size: obj.contentLength ?? variant.byteSize, mtime: now })` respecting backpressure (never buffering full blobs across the archive). Record `checksums["media/" + key] = hash.digest("hex")` and increment `mediaFiles`.
     3. **`media/avatars/{userId}/{avatarHash16}.webp`:** Iterate `userProfiles` in deterministic order where `avatarHash16 !== null`. Stream each `avatars/${id}/${avatarHash16}.webp` from `blobStore.getStream(key)` through a `sha256` pass-through into `pack.entry({ name: "media/" + key, size: obj.contentLength, mtime: now })` (note: if `obj.contentLength` is unavailable from an adapter, buffer only that single `<= 25 KB` avatar to supply the exact tar header `size`). Record `checksums["media/" + key]` and increment `mediaFiles`.
     4. **`manifest.json` (WRITTEN FINAL):** Serialize exact `home-bar-export/v1` manifest:
        ```json
        {
          "schemaVersion": "home-bar-export/v1",
          "exportedAt": "2026-12-19T09:30:00Z",
          "counts": {
            "userProfiles": 0,
            "canonicalIngredients": 0,
            "stockedBottles": 0,
            "cocktails": 0,
            "recipeItems": 0,
            "cocktailPhotos": 0,
            "reviews": 0,
            "reviewHides": 0,
            "promotionCocktailOverrides": 0,
            "mediaFiles": 0
          },
          "checksums": {
            "data.json": "..."
          }
        }
        ```
        Write `pack.entry({ name: "manifest.json", size: manifestBuf.byteLength, mtime: now }, manifestBuf)` and call `pack.finalize()`.
   - **Mid-Stream Error & Client-Abort Handling:**
     - If any R2 `getStream` returns `null` or errors mid-stream after `200 OK` headers are sent: do **NOT** write `manifest.json` and do **NOT** call `pack.finalize()`; immediately call `pack.destroy(err)` and `gzip.destroy(err)` so the HTTP transfer aborts before the gzip CRC/ISIZE trailer (causing browsers, `curl`, and `tar -tzf` to fail noisily rather than silently accepting a truncated archive), log full diagnostics with `requestId` and failing key, and release `exportInProgress = false`.
     - If `req.signal` aborts mid-stream: destroy active R2 stream, `pack`, and `gzip` immediately and release `exportInProgress = false`.

5. **OpenAPI 3.1 Registration & Folded Co-Host Export UI (`src/app/(admin)/admin/export/page.tsx`):**
   - Register `POST /api/v1/admin/export` with `STR-003`'s registry and append it to `home-bar-app:src/lib/openapi/manifest.ts` with `application/gzip` `200` response, `COHOST_BROWSER`-only security annotation, `API Token` hard-ban note, and `400`/`401`/`403`/`429`/`503` envelopes.
   - Server-render `src/app/(admin)/admin/export/page.tsx` (no admin layout guard; the page itself calls `STR-009`'s `authenticatePage({ allowedPrincipals: ["COHOST_BROWSER"], isPromotionRoute: false, isCoHostOnly: true, failureMode: "html_gate_redirect" } satisfies RoutePolicy)` and never sets cookies during render), `360px`+ responsive with zero horizontal scroll (`NFR-002`), with a focused client action component:
     - **Private Backup Warning Callout (`NFR-004`, `ADR-001` §6):** Prominently states what is included (Cocktails, recipes, inventory, Promotion Mode settings, Reviews + retained hides, reviewer display names, and Home Bar-held photo/avatar copies), what is excluded (0 email addresses, House Codes, OAuth tokens, sessions, or API Tokens), and instructs the Co-Host to store the `.tar.gz` privately (never in public buckets or Git; encrypt if uploading to cloud storage).
     - **Export Action & Duplicate-Click Lock:** Button `"Download Portable Backup (.tar.gz)"` submits `fetch("/api/v1/admin/export", { method: "POST", credentials: "same-origin" })`, immediately sets `isExporting = true` (`disabled` button + accessible live status `"Preparing and streaming backup..."`) until download completes or fails.
     - **Download & Error Handling:** On `200 OK`, reads filename from `Content-Disposition` (fallback `home-bar-backup.tar.gz`), creates an ephemeral `Blob` download link, clicks it, and revokes the `ObjectURL` immediately. On `429 RATE_LIMITED`, displays retryable notice with `Retry-After` seconds; on `503 SERVICE_UNAVAILABLE`, displays retryable notice (`"Another backup export is currently running. Retry in 30 seconds."`); on network/stream failure, displays a non-destructive retryable error banner without leaving the button stuck disabled.

## Acceptance Criteria

- [ ] A failed export (DB snapshot or mid-stream) still counts against the `2 / 15m` quota; a `503` lock rejection does not. A locked guest receives `403 FORBIDDEN_COHOST_REQUIRED`.
- [ ] `POST /api/v1/admin/export` succeeds (`200 OK`, `Content-Type: application/gzip`, `Cache-Control: no-store`, `Vary: Cookie`, `X-RateLimit-*`) strictly for `COHOST_BROWSER` (including when `hb_display` coexists), streaming a valid `.tar.gz` archive.
- [ ] Extracted archive contains entries in exact order: `data.json`, `media/cocktails/...`, `media/avatars/...`, and `manifest.json` as the **final** entry with `schemaVersion: "home-bar-export/v1"`, exact entity counts, and SHA-256 checksums matching every extracted file byte-for-byte.
- [ ] `data.json` preserves `userProfiles[].googleSub` and all `reviews[]` + `reviewHides[]` (including `DeletedWithRetainedHide` tombstones) while containing **0** occurrences of email addresses (`verifiedEmail`), House Code secrets, OAuth tokens, session records, Pairing Codes, Display Sessions, API Token secrets/hashes, or `hiddenByApiTokenId`.
- [ ] Any `API Token` (including `admin`) receives `403 API_TOKEN_ACTION_FORBIDDEN` (`details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`); cross-origin cookie `POST` receives `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`); sole active `DISPLAY_SESSION` receives `403 FORBIDDEN_SCOPE`; non-Co-Host receives `403 FORBIDDEN_COHOST_REQUIRED`.
- [ ] A second overlapping export request while one is active receives `503 SERVICE_UNAVAILABLE` (`Retry-After: 30`, `retryable: true`) without interrupting the first export or burning the caller's `2 / 15m` quota; a 3rd export within 15 minutes receives `429 RATE_LIMITED` (`Retry-After`, `X-RateLimit-Remaining: 0`, `retryable: true`).
- [ ] Mid-stream R2 read failure destroys the gzip stream before writing `manifest.json` or gzip trailer (so `tar -tzf` / gunzip deterministically reports corruption) and releases the `max 1` export lock cleanly.
- [ ] `src/app/(admin)/admin/export/page.tsx` renders at `360px` width with zero horizontal scroll, displays the private-backup warning, disables duplicate clicks during active export, and surfaces `429`/`503` errors cleanly.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `API Token` (`read`, `write`, or `admin`) calls `POST /api/v1/admin/export` | `403 API_TOKEN_ACTION_FORBIDDEN` (`details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`). |
| Cookie `POST` with mismatched `Origin`/`Referer` header | `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`). |
| Revoked/expired `hb_display` calls `POST /api/v1/admin/export` (sole cookie) | Auth-before-scope: `401 DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` + clears `hb_display`. |
| Active `hb_display` calls `POST /api/v1/admin/export` (sole cookie) | `403 FORBIDDEN_SCOPE`, preserves `hb_display`. |
| Empty household database (`0` cocktails, `0` photos, `0` reviews) | Streams valid `.tar.gz` containing `data.json` (empty arrays + default `promotionModeSettings`) and final `manifest.json` (`mediaFiles: 0`). |
| Concurrent `POST /api/v1/admin/export` while stream 1 is active | Request 2 returns `503 SERVICE_UNAVAILABLE` (`Retry-After: 30`); stream 1 completes normally; request 2's quota is unchanged. |
| 3rd `POST /api/v1/admin/export` by same Co-Host within 15 minutes | Returns `429 RATE_LIMITED` with `Retry-After`, `X-RateLimit-Limit: 2`, `X-RateLimit-Remaining: 0`, `X-RateLimit-Reset`. |
| R2 object missing (`getStream` returns `null`) or network error mid-stream | Destroys tar & gzip streams before trailer/EOF (no `manifest.json`), logs `requestId` + key, releases `max 1` lock. |
| Client cancels download mid-stream | `req.signal` aborts active R2/tar/gzip streams immediately and releases `max 1` lock. |
| `getCatalogExportProjection` snapshot isolation, concurrent-write test, and auth ordering *(routed from `STR-019` review `DI-N1`, `DI-N2`, `SEC-N2`)* | Always authorize before calling export projections, pass a `REPEATABLE READ READ ONLY` transaction (never `READ COMMITTED`), and include a concurrent-write snapshot consistency test in the export integration suite. |
| Exported Review timestamps & full-table review/hide export memory *(routed from `STR-026` review `DI-N2`, `RES-N1`)* | Document that whole-second ISO timestamps are accepted for portable export; include `reviews` + `review_hides` row counts in the `512 MB` and `statement_timeout` export checks. |
| Pull-based Web `ReadableStream` wrapper & `60s` no-progress stall watchdog *(routed from `STR-017` review `COR-N6`)* | Implemented a pull-based Web `ReadableStream` wrapper (avoiding Node 22 `Readable.toWeb` abort crashes) with a `60s` no-progress idle watchdog re-armed on each pulled chunk so a stalled client cannot hold the `max 1` export lock indefinitely. |

## Verification

- Verified by `VER-003` (`home-bar-app:tests/media/portable-export.integration.test.ts` Cases `T22`–`T25`, and `home-bar-app:tests/media/export-ui.e2e.spec.ts` Case `T26`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/media/portable-export.integration.test.ts` and `DATABASE_URL="$TEST_DATABASE_URL" npx playwright test --project=mobile-360 tests/media/export-ui.e2e.spec.ts` in `home-bar-app` (full test env vars in `VER-003`).
