---
id: STR-022
type: str
title: "Implement Cocktail Photo Gallery Routes with Out-of-Tx Upload and Atomic Hero Auto-Promotion"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-004, DOM-003]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-022: Implement Cocktail Photo Gallery Routes with Out-of-Tx Upload and Atomic Hero Auto-Promotion

## Goal

Implement `CMP-002` / `CTR-004`'s sole external HTTP and OpenAPI 3.1 Cocktail Photo Gallery service (`src/modules/catalog/photo-service.ts`) and four `/api/v1/cocktails/{cocktailId}/photos*` Route Handlers (`POST`, `PATCH`, `PUT .../order`, `DELETE`), executing `CMP-005` `processAndUploadCocktailPhoto` strictly outside PostgreSQL transactions with `cocktails FOR UPDATE` deferred-constraint commit locking, atomic `+1` `displayOrder` collision shifting, `20`-photo cap enforcement, and atomic `REV-002 [D1]` Hero Photo auto-promotion on delete.

## Scope

**In Scope:**

- Gallery mutation service `home-bar-app:src/modules/catalog/photo-service.ts` coordinating `CMP-005`'s `CTR-007` in-process helpers (`processAndUploadCocktailPhoto`, `rollbackUploadedPhotoKeys`, `buildCocktailPhotoKeys`, `enqueueMediaDeletions`, `triggerOutboxDrain`) with `DOM-003` PostgreSQL `FOR UPDATE` transactions.
- Sole external HTTP Route Handlers for all four Cocktail Photo gallery operations:
  - `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/route.ts` (`POST /api/v1/cocktails/{cocktailId}/photos`, `multipart/form-data`)
  - `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/[photoId]/route.ts` (`PATCH` and `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}`)
  - `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/order/route.ts` (`PUT /api/v1/cocktails/{cocktailId}/photos/order`)
- Sole OpenAPI 3.1 registration of all four `/api/v1/cocktails/{cocktailId}/photos*` routes (`src/lib/openapi/registry.ts`), appended to `home-bar-app:src/lib/openapi/manifest.ts` (`REV-006 [B1]`, `REV-008 [B1]`).

**Out of Scope:**

- Binary image decoding (`sharp` / `libheif`), `<= 10 MB` streaming cap, EXIF stripping, `max 2` semaphore, WebP derivative encoding, `MediaBlobStore` adapters, and outbox/orphan sweepers (owned by `CMP-005` in `STR-004`, `STR-013`, `STR-015`).
- Gated media delivery routes (`GET /api/v1/media/cocktails/[photoId]/[variant]`, owned by `CMP-005` in `STR-016`).
- Co-Host photo gallery UI components (owned by `STR-024`).

## Target Files / Modules

- `home-bar-app:src/modules/catalog/photo-service.ts` — Exports `uploadCocktailPhoto`, `updateCocktailPhoto`, `reorderCocktailPhotos`, and `deleteCocktailPhoto` with injectable `CTR-007` media/outbox adapters.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/route.ts` — `POST /api/v1/cocktails/{cocktailId}/photos` (`multipart/form-data`) + OpenAPI registration.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/[photoId]/route.ts` — `PATCH` & `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/photos/order/route.ts` — `PUT /api/v1/cocktails/{cocktailId}/photos/order` + OpenAPI registration.
- `home-bar-app:src/lib/openapi/manifest.ts` — Appends the four photo route registrations.

## Implementation Details

1. **Authorization, CSRF, Rate Limits & Idempotency (`CTR-004`, `STR-009`):**
   - All four routes allow `COHOST_BROWSER` and `API_TOKEN` with `requiredApiTokenScope: "write"` and **`isCoHostOnly: true`** (`write` or `admin`; `read` → `403 API_TOKEN_INSUFFICIENT_SCOPE`; Bar Guest including `BAR_GUEST_AUTH_LOCKED` → `403 FORBIDDEN_COHOST_REQUIRED`; sole active `DISPLAY_SESSION` → `403 FORBIDDEN_SCOPE` after `401 DISPLAY_SESSION_*`; cookie CSRF mismatch → `400 BAD_REQUEST` `csrf_origin_mismatch`).
   - Rate-limit buckets (`STR-009`):
     - `POST .../photos`: `rateLimitBucket: "photo_upload"` (`10 uploads / min` keyed by `apiTokenId` or Co-Host `userProfileId`).
     - `PATCH`, `PUT .../order`, `DELETE`: `rateLimitBucket: "api_mutation"` (`30 req / min`, burst `10` per `apiTokenId`).
   - Declare each route policy with `satisfies RoutePolicy`. Emit `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)` on every `2xx` response (`X-RateLimit-*` on `API_TOKEN` calls) and forward `auth.setCookieHeaders`.
   - Every `422` uses `details.fields` entries shaped `{ field, code, message }`.
   - Malformed UUID path params (`cocktailId`, `photoId`) return `400 BAD_REQUEST`.

2. **Upload Cocktail Photo (`POST /api/v1/cocktails/{cocktailId}/photos`, `201 Created`, `REV-009 [S1]`):**
   - **Content-Type & Multipart Parsing:** Require `Content-Type` starting with `multipart/form-data` (`415 UNSUPPORTED_MEDIA_TYPE` otherwise). Parse multipart parts streaming-first (aborting early if `file` exceeds `10 MB` before buffering unbounded bytes into memory):
     - `file` (required binary stream; missing → `400 BAD_REQUEST`).
     - `isHero` (optional form text `"true"` | `"false"`; any other non-empty string → `422 VALIDATION_ERROR`).
     - `displayOrder` (optional non-negative base-10 integer `>= 0`; invalid → `422 VALIDATION_ERROR`).
     - `altText` (optional string; trimmed, empty/whitespace → `null`; `> 200` chars → `422 VALIDATION_ERROR`).
   - **Optional `Idempotency-Key` (`ADR-004`):** When `Idempotency-Key` is supplied, compute `requestFingerprint` (SHA-256 over normalized metadata fields plus the SHA-256 of the uploaded `file` bytes, bounded by the `10 MB` cap) before invoking `sharp`, and run `STR-009` `lookupIdempotencyKey({ actorKey, idempotencyKey, method, path, requestFingerprint })` as a short read-only pre-check: matching replay immediately returns cached `201 Created` photo JSON with zero `sharp`/R2 work; mismatched payload returns `409 IDEMPOTENCY_KEY_CONFLICT`. On a cache miss, execute Step 1 and Step 2 strictly outside any PostgreSQL transaction, then wrap Step 3's short DB commit transaction in `withIdempotencyKey` (if a concurrent duplicate won the race and returns `replayed: true`, invoke `rollbackUploadedPhotoKeys` on the newly uploaded redundant keys and return the winning cached `201` response).
   - **Step 1 — Pre-Check (Short Read, ZERO Row Locks Held):**
     - Verify `cocktails[cocktailId]` exists (`404 NOT_FOUND`) and `COUNT(cocktail_photos WHERE cocktail_id = $1) < 20` (`422 VALIDATION_ERROR` with `details.fields` `"Gallery limit of 20 photos reached"` if already `>= 20`).
   - **Step 2 — Out-of-Transaction Binary Pipeline (`CTR-007` `STR-013`, `REV-009 [S1]`):**
     - Allocate fresh UUIDv7 `photoId`.
     - Invoke `const { variants } = await processAndUploadCocktailPhoto(cocktailId, photoId, fileStream)` **strictly outside any PostgreSQL transaction** so zero DB connections, transactions, or `FOR UPDATE` row locks are ever held across `sharp` transcoding or Cloudflare R2 network uploads.
     - Propagate pipeline errors directly (`413 PAYLOAD_TOO_LARGE`, `415 UNSUPPORTED_MEDIA_TYPE`, `422 VALIDATION_ERROR`, and `503 SERVICE_UNAVAILABLE` preserving `Retry-After: 5` when `CMP-005`'s `max 2` `sharp` semaphore saturates).
   - **Step 3 — Short Atomic Commit Transaction (`cocktails FOR UPDATE`) + R2 Rollback on Failure:**
     - Wrap the DB transaction in `try / catch`:
       1. Acquire `SELECT id FROM cocktails WHERE id = $1 FOR UPDATE`. If Cocktail was concurrently deleted → throw `NotFoundError` (`404 NOT_FOUND`).
       2. Re-read `SELECT count(*)::int AS cnt, COALESCE(MAX(display_order), -1)::int AS max_order FROM cocktail_photos WHERE cocktail_id = $1`. If `cnt >= 20` (concurrent upload race hit cap) → throw `ValidationError` (`422 VALIDATION_ERROR`).
       3. Compute `effectiveIsHero = cnt === 0 ? true : requestedIsHero === true` (**forced `true` in `NoPhotos` regardless of caller input** per `DOM-003` Invariant 4).
       4. If `effectiveIsHero && cnt >= 1`, demote prior Hero first: `UPDATE cocktail_photos SET is_hero = false WHERE cocktail_id = $1 AND is_hero = true`.
       5. Compute `effectiveDisplayOrder`:
          - When `displayOrder` omitted: `cnt === 0 ? 0 : max_order + 1`.
          - When `displayOrder` explicitly provided: check if a row with `display_order = requested` exists on `cocktailId`; if so, execute `UPDATE cocktail_photos SET display_order = display_order + 1 WHERE cocktail_id = $1 AND display_order >= $requested` (relies on `DEFERRABLE INITIALLY DEFERRED` constraint from `STR-018` — zero `23505` errors).
       6. Insert the new `cocktail_photos` row (`id: photoId`, `cocktail_id`, `is_hero: effectiveIsHero`, `display_order: effectiveDisplayOrder`, `alt_text`, `mime_type: "image/webp"`, `thumb_*`, `detail_*`, `display_*`, `created_at: now`) and update `cocktails.updated_at = now`.
     - **On ANY DB transaction failure (including concurrent `404` or `>= 20` `422`):** Call `await rollbackUploadedPhotoKeys(Object.values(buildCocktailPhotoKeys(cocktailId, photoId)))` (`STR-013`, best-effort non-throwing) before re-throwing the error so zero orphaned R2 blobs or dangling DB pointers remain.
   - Return `201 Created` with the serialized `CocktailPhoto` object (`id`, `isHero`, `displayOrder`, `altText`, `variants`, `createdAt`).

3. **Update Photo Metadata / Designate Hero (`PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}`, `200 OK`):**
   - Require `Content-Type: application/json` (`415` otherwise).
   - Strict Zod `.strict()` body schema: `{ isHero?: z.boolean(), altText?: z.string().nullable() }` requiring at least one key (`{}` or unknown keys including **`displayOrder`** → **`422 VALIDATION_ERROR`** per `DOM-003` Invariant 10 & `CTR-004`). Normalize `altText` (`trim()`, empty/whitespace → `null`, `> 200` chars → `422`).
   - Inside `cocktails FOR UPDATE` transaction:
     1. Lock parent `cocktails` row (`404 NOT_FOUND` if missing) and fetch `cocktail_photos` row `WHERE id = $photoId AND cocktail_id = $cocktailId` (`404 NOT_FOUND` if missing).
     2. If `body.isHero === false && photo.isHero === true`: abort with **`422 VALIDATION_ERROR`** (`DOM-003` Invariant 6: cannot un-Hero without designating a replacement). (`isHero: false` on an already non-Hero photo is an idempotent no-op.)
     3. If `body.isHero === true && !photo.isHero`: atomically demote prior Hero (`UPDATE cocktail_photos SET is_hero = false WHERE cocktail_id = $1 AND is_hero = true`) then promote target photo (`is_hero = true`).
     4. Apply `altText` update if provided, bump `cocktails.updated_at = now`, commit, and return `200 OK` serialized `CocktailPhoto`.

4. **Reorder Cocktail Gallery (`PUT /api/v1/cocktails/{cocktailId}/photos/order`, `200 OK`):**
   - Require `Content-Type: application/json` (`415` otherwise). Validate `{ photoIds: z.array(uuidSchema) }`.
   - Inside `cocktails FOR UPDATE` transaction:
     1. Verify Cocktail exists (`404 NOT_FOUND`).
     2. Fetch all existing `cocktail_photos` rows for `cocktailId`.
     3. Validate `photoIds` has zero duplicates and matches the exact set of existing photo IDs on `cocktailId` (mismatch in length, duplicates, missing photo ID, or foreign photo ID → **`422 VALIDATION_ERROR`**).
     4. Assign contiguous `display_order = 0..N-1` according to `photoIds` index inside the deferred-constraint transaction (`is_hero` flags preserved unchanged) and bump `cocktails.updated_at = now`.
     5. Return `200 OK` `{ cocktailId, photos: [...] }` ordered `displayOrder ASC`.

5. **Delete Cocktail Photo with Atomic Hero Auto-Promotion (`DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}`, `200 OK`, `REV-002 [D1]`):**
   - Execute inside one PostgreSQL transaction:
     1. Acquire `SELECT id FROM cocktails WHERE id = $1 FOR UPDATE` (`404 NOT_FOUND` if Cocktail missing).
     2. Fetch target photo `WHERE id = $photoId AND cocktail_id = $cocktailId` (`404 NOT_FOUND` if missing).
     3. Delete target photo (`DELETE FROM cocktail_photos WHERE id = $photoId`).
     4. Enqueue all 3 derivative keys atomically in `tx`: `await enqueueMediaDeletions(tx, Object.values(buildCocktailPhotoKeys(cocktailId, photoId)))` (`STR-015`).
     5. Query remaining photos for `cocktailId` ordered strictly by **`display_order ASC, created_at ASC, id ASC`**.
     6. Set `remainingPhotoCount = remaining.length` and `promotedHeroPhotoId: string | null = null`.
     7. **Atomic `REV-002 [D1]` Hero Auto-Promotion:** If `target.isHero === true && remainingPhotoCount >= 1`, promote `remaining[0]` (`UPDATE cocktail_photos SET is_hero = true WHERE id = $1`) and set `promotedHeroPhotoId = remaining[0].id` inside the SAME transaction before commit.
     8. Update `cocktails.updated_at = now` and commit.
   - Immediately post-commit, invoke `triggerOutboxDrain()` (`STR-015`, non-blocking best-effort; transient R2 deletion failure never fails the `200 OK` response because `media_deletion_outbox` retries durably).
   - Return `200 OK` `{ deletedPhotoId: photoId, promotedHeroPhotoId, remainingPhotoCount }`.

6. **Sole OpenAPI 3.1 Registration (`src/lib/openapi/registry.ts` + `manifest.ts`):**
   - Register all four `/api/v1/cocktails/{cocktailId}/photos*` routes (including `multipart/form-data` schema for `POST`, strict `{ isHero?, altText? }` for `PATCH`, `{ photoIds }` for `PUT .../order`, and `deletedPhotoId`/`promotedHeroPhotoId`/`remainingPhotoCount` for `DELETE`, plus `413`/`415`/`422`/`429`/`503` with `Retry-After: 5`).

## Acceptance Criteria

- [ ] `POST /api/v1/cocktails/{cocktailId}/photos` invokes `processAndUploadCocktailPhoto` strictly outside any DB transaction, propagates `413`/`415`/`422` and `503` (`Retry-After: 5`) cleanly, forces `isHero = true` on `NoPhotos` regardless of caller input, shifts colliding `displayOrder` rows upward by `+1` atomically with zero `23505` errors, and rejects the 21st photo (including under concurrent uploads) with `422 VALIDATION_ERROR` while rolling back uploaded R2 keys.
- [ ] `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` atomically swaps Hero designation when `isHero: true`, rejects `isHero: false` on the active Hero Photo with `422 VALIDATION_ERROR`, and rejects `displayOrder` in the request body with `422 VALIDATION_ERROR`.
- [ ] `PUT /api/v1/cocktails/{cocktailId}/photos/order` atomically reorders contiguous `0..N-1` `displayOrder` values inside the deferred-constraint transaction while preserving `isHero`, rejecting non-permutations or duplicate IDs with `422 VALIDATION_ERROR`.
- [ ] `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` atomically deletes the row, enqueues all 3 derivative keys into `media_deletion_outbox`, promotes the remaining photo with lowest `displayOrder` (tie-break `createdAt ASC, id ASC`) when deleting a Hero Photo (`promotedHeroPhotoId` non-null), transitions cleanly to `NoPhotos` (`promotedHeroPhotoId: null, remainingPhotoCount: 0`) when deleting the last photo, and triggers post-commit `triggerOutboxDrain()`.
- [ ] Concurrent photo uploads, Hero switches, reorders, and Hero deletions on the same Cocktail serialize cleanly via `cocktails FOR UPDATE` without ever leaving `0` Heroes (when `>= 1` photo exists), `2` Heroes, or unhandled `23505` errors.
- [ ] `GET /api/v1/openapi.json` publishes all four `/api/v1/cocktails/{cocktailId}/photos*` routes owned exclusively by `STR-022`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Upload first photo to a `NoPhotos` Cocktail with form field `isHero=false` | Forced `isHero: true` and `displayOrder: 0` (`DOM-003` Invariant 4); returns `201 Created`. |
| Upload photo with explicit `displayOrder=0` when photos `[0, 1, 2]` already exist | Inside `cocktails FOR UPDATE` deferred-constraint tx, shifts existing `[0, 1, 2]` to `[1, 2, 3]` and inserts new photo at `displayOrder: 0`; zero `23505` errors. |
| Two concurrent uploads race on a Cocktail that already has `19` photos | Both pass pre-check and encode out-of-tx; `cocktails FOR UPDATE` serializes commits: winner inserts photo #20 (`201 Created`), loser sees `cnt === 20`, rolls back its 3 R2 blobs via `rollbackUploadedPhotoKeys`, and returns `422 VALIDATION_ERROR`. |
| `CMP-005` `max 2` `sharp` transform semaphore saturates during `POST .../photos` | Returns `503 SERVICE_UNAVAILABLE` (`retryable: true`) with `Retry-After: 5` header and zero DB writes. |
| Cocktail is deleted while a photo upload is encoding in `sharp` | Short commit tx sees `cocktails FOR UPDATE` return 0 rows, calls `rollbackUploadedPhotoKeys`, and returns `404 NOT_FOUND`. |
| `PATCH .../photos/{heroId}` sends `{ "isHero": false }` or `{ "displayOrder": 2 }` | Rejected with `422 VALIDATION_ERROR` (`DOM-003` Invariants 6 & 10). |
| `DELETE .../photos/{heroId}` when remaining photos exist at `displayOrder: 2` and `displayOrder: 5` | Atomically deletes hero, enqueues 3 outbox keys, promotes photo at `displayOrder: 2`, returns `200 OK` with `promotedHeroPhotoId` and `remainingPhotoCount: 2`. |
| `DELETE .../photos/{nonHeroId}` | Deletes photo, enqueues 3 outbox keys, preserves current Hero, returns `200 OK` with `promotedHeroPhotoId: null`. |
| Transient R2 failure when post-commit `triggerOutboxDrain()` runs | `DELETE` still succeeds (`200 OK`); durable `media_deletion_outbox` rows retry cleanly in background (`STR-015`). |
| Unbounded concurrent buffered uploads, stalled/disconnected upload stream, or hanging `rollbackUploadedPhotoKeys` *(routed from `STR-013` review `RES-N1`, `RES-N2`, `RES-N3`, and blocking issue `#22` `RES-N4`)* | Bound concurrent in-flight multipart uploads before buffering 10 MB payloads; handle stalled/disconnected clients and verify early `413` stream destroy does not hang the multipart parser; cap wait time on `rollbackUploadedPhotoKeys` on DB failure; settle issue `#22` (40 MP progressive/interlaced RAM vs 512 MB container) before exposing `POST .../photos`. |
| Updating `VER-003` OpenAPI `/photos*` assertions & capping concurrent uploads *(routed from `VER-003` audit `COR-N1`, `RES-N2`)* | Once `STR-022` registers `/api/v1/cocktails/{cocktailId}/photos*`, update the "no `/photos*` path" assertions in `tests/media/portable-export.integration.test.ts` and `tests/media/media-streaming.integration.test.ts` to assert single-owner registration (and enforce bounded concurrent upload concurrency before 10 MB buffering). |
| Per-pipeline `sharp` timeout ceiling & bounded upload concurrency *(routed from Wave 0A PR #79 review `RES-N1`, `RES-N2`, `RES-N3`; `#22`/`#23` resolved in PR #79)* | `processAndUploadCocktailPhoto` enforces a per-pipeline `15s` `sharp` deadline (nominal ceiling up to ~`225s` across decodes/encodes) and exclusive dual-slot semaphore for `> 12 MP` progressive/interlaced inputs; do not assume a `15s` end-to-end route cap (`RES-N1`), bound concurrent in-flight multipart uploads BEFORE buffering `10 MiB` (`RES-N2`), and note that `503 image_processing_timeout` is retryable so callers/clients must cap automatic retries (`RES-N3`). |

## Verification

- Story prerequisites: `STR-003`, `STR-009`, `STR-013`, `STR-015`, `STR-018`.
- Verified by `VER-004` (`home-bar-app:tests/catalog/photo-gallery.integration.test.ts`, Cases `T22`–`T26`) executed via `npm run test:integration -- tests/catalog/photo-gallery.integration.test.ts` in `home-bar-app`.
