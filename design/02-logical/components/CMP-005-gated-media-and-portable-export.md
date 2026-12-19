---
id: CMP-005
type: cmp
title: "Gated Media and Portable Export"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  parent: [SYS-001]
  consumes: [CTR-002, CTR-003, CTR-005, CTR-006]
  exposes: [CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CMP-005: Gated Media and Portable Export

## Purpose & Boundaries

`CMP-005` owns Home Bar's private media storage adapter (`MediaBlobStore`), synchronous bounded-concurrency image validation and WebP derivative processing pipeline (`sharp` with `libvips` + `libheif`), SSRF-safe Home Bar-held Google reviewer avatar ingestion helper, same-origin authenticated media streaming routes, transactional deletion outbox and orphan blob sweeper, and the two-layer open-format portable backup export subsystem (including the folded Co-Host Backup Export UI action), implementing `ADR-001`, `ADR-003`, `NFR-001`, `NFR-002`, and `NFR-004`.

**Explicitly Out of Scope (Owned by Sibling Components):**
- `CMP-005` does **not** own OIDC login flows, session/token verification logic, or `UserProfile` identity persistence (`CMP-001` / `CTR-002` / `DOM-001` / `DOM-002`)—it delegates request authentication to `CMP-001` and exposes an in-process `ingestGoogleAvatar(userId, pictureUrl)` helper executed **outside** any DB transaction so **`CMP-001` remains the sole writer of `user_profiles`**.
- `CMP-005` does **not** own the `/api/v1/cocktails/{cocktailId}/photos*` HTTP & OpenAPI 3.1 routes (`POST`, `PATCH`, `PUT .../order`, `DELETE`), the `Cocktail`/`RecipeItem`/`CocktailPhoto` domain aggregate (`DOM-003`), or `Makeable` inventory state (`DOM-004`). **`CMP-002` / `CTR-004` is the sole HTTP & OpenAPI 3.1 owner of `/api/v1/cocktails/{cocktailId}/photos*`** and invokes `CMP-005`'s in-process media processing and outbox helpers (`CTR-007`).
- `CMP-005` does **not** own `Review` persistence (`DOM-005` under `CMP-003`) or `PromotionModeSettings` (`DOM-006` under `CMP-004`); gated media eligibility checks and portable exports invoke allowlisted in-process read projections exposed by `CTR-002`, `CTR-003`, `CTR-005`, and `CTR-006` rather than reading sibling tables directly.

## Responsibilities

### 1. Private Object Storage (`MediaBlobStore`)
- Encapsulates object storage behind a provider-agnostic `MediaBlobStore` interface (`put`, `getStream`, `delete`, `listPrefix`) with two adapters (`ADR-003`):
  - **Production adapter:** Private **Cloudflare R2** bucket via `@aws-sdk/client-s3` (public `r2.dev` subdomain disabled, zero public bucket policies or ACLs, `$0/month` within R2's 10 GB free tier per `ADR-001` / `ADR-003`).
  - **Development / test / self-hosted adapter:** Local filesystem or local S3-compatible emulator behind the exact same interface and key layout.
- Enforces **derivatives-only storage at rest** (raw phone camera uploads are processed in memory and discarded after derivative generation so zero raw EXIF/GPS files persist) using immutable deterministic keys (`ADR-003`):
  - Cocktail Photo derivatives: `cocktails/{cocktailId}/{photoId}/{variant}.webp` (`variant` ∈ `thumb`, `detail`, `display`).
  - Home Bar-held reviewer avatars: `avatars/{userId}/{avatarHash16}.webp` (16-char lowercase hex SHA-256 prefix of processed WebP bytes).

### 2. In-Process Bounded-Concurrency Cocktail Photo Pipeline (`NFR-002`, `ADR-003`, `REV-004 [D4]`)
- Exposes `processAndUploadCocktailPhoto(cocktailId, photoId, fileStream)` inside `CTR-007` for `CMP-002`'s `POST /api/v1/cocktails/{cocktailId}/photos` route handler (`CTR-004`).
- Enforces the **`10 MB`** (`10,485,760` bytes) streaming binary cap (`413 PAYLOAD_TOO_LARGE`).
- Verifies file type strictly via **magic-byte inspection** + full decoder validation—accepting JPEG (`FF D8 FF`), PNG (`89 50 4E 47 0D 0A 1A 0A`), still WebP (`RIFF....WEBP`), and HEIC/HEIF (`ftyp` brands `heic`, `heix`, `mif1`, `msf1`, `hevc`); rejecting SVG, animated GIF/WebP/APNG, PDF, TIFF, BMP, and non-image binaries (`415 UNSUPPORTED_MEDIA_TYPE`) or corrupt image streams (`422 VALIDATION_ERROR`).
- Guards container memory (`512 MB` budget per `ADR-001`) with pre-decode header dimension checks (`width > 0`, `height > 0`, max edge `<= 10,000 px`, max pixels `<= 40,000,000` / `40 MP`) and a per-process **bounded concurrency semaphore (`max 2` concurrent `sharp` transforms)** that queues briefly (`<= 3s`) before throwing **`503 SERVICE_UNAVAILABLE`** with **`Retry-After: 5`**.
- Applies EXIF `Orientation` upright rotation, converts color space to standard **sRGB**, strips **100%** of EXIF/GPS/IPTC/XMP metadata, and encodes three aspect-preserving WebP variants (`fit: inside`, no upscaling) with adaptive quality step-down (`ADR-003`):
  - `thumb`: max `640 × 640`, quality `78` (step-down to `65`) → target **`<= 150 KB`** (`NFR-002`).
  - `detail`: max `1200 × 1200`, quality `82` (step-down to `72`) → target **`<= 300 KB`**.
  - `display`: max `2048 × 2048`, quality `82` (step-down to `70`) → target **`<= 600 KB`** (`NFR-002`, `NFR-003`).
- Uploads all 3 derivatives to `MediaBlobStore`, executes immediate best-effort blob deletion rollback if any upload fails, and returns `{ variants }` metadata (`url`, `width`, `height`, `byteSize`, `mimeType: "image/webp"`) so `CMP-002` persists the `CocktailPhoto` row inside its locked `DOM-003` PostgreSQL transaction (and invokes rollback deletion via `CMP-005` if the DB commit fails).

### 3. SSRF-Safe Google Reviewer Avatar Ingestion Helper (`NFR-001`, `EXT-001`, `ADR-003`)
- Exposes `ingestGoogleAvatar(userId, pictureUrl)` inside `CTR-007`, invoked in-process by `CMP-001` during Google OIDC sign-in callbacks **strictly outside any PostgreSQL transaction** so guest phones and Promotion Mode displays never load profile images from Google directly (`REV-002 [G5]`):
  - Validates URL strictly: `https` scheme, default port `443`, no embedded userinfo, hostname matching `^lh[3-6]\.googleusercontent\.com$`, rejects IP literals and private/loopback/link-local DNS resolutions, disables redirects (or allows max `1` hop with full re-validation).
  - Enforces `<= 2s` connect timeout, `<= 5s` total transfer timeout, streaming `<= 2 MB` cap, magic-byte validation (JPEG/PNG/WebP), and `<= 4096 × 4096` dimensions.
  - Strips metadata, converts to sRGB, renders exact `128 × 128` (`fit: cover`, centered crop) WebP `avatar` derivative (quality `80`, **`<= 25 KB`**), computes `avatarHash16`, uploads `avatars/{userId}/{avatarHash16}.webp` to `MediaBlobStore` (idempotently / skipping duplicate writes when unchanged), and returns `{ avatarHash16 }`.
  - **`CMP-001` remains the sole writer of `user_profiles`:** `CMP-001` persists `UserProfile.avatarHash16` in its own transaction and calls `enqueueMediaDeletions(tx, [oldAvatarKey])` + post-commit `triggerOutboxDrain()` whenever `avatarHash16` changes.
  - Never aborts sign-in on fetch/decode failure: returns `{ avatarHash16: null }` (or error signal) so `CMP-001` retains any previous Home Bar-held copy or falls back cleanly to `avatarHash16 = null` (rendered as an initials badge).

### 4. Same-Origin Authenticated Media Streaming (`REV-004 [D2]`, `REV-002 [D5]`)
- Serves `GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}` uniformly for browser cookies (`hb_guest_pass`, `hb_identity`, `hb_display`) and `Authorization: Bearer` `API Tokens` (`read`+).
- Evaluates authentication and per-caller eligibility scoping **strictly before** `If-None-Match` (`ETag`) checks, `404 NOT_FOUND` existence checks, or R2 reads by invoking in-process read projections from `CTR-002`, `CTR-003`, `CTR-005`, and `CTR-006`:
  - For `Promotion Display Sessions` (`hb_display`), enforces `401 DISPLAY_SESSION_*` before `403 FORBIDDEN_SCOPE`, evaluates Promotion Deck eligibility (`403 FORBIDDEN_SCOPE`) **before** `404 NOT_FOUND`, restricts Cocktail Photos strictly to **`variant === "display"`** (`thumb`/`detail` → `403 FORBIDDEN_SCOPE`) of Hero Photos belonging to currently eligible Promotion Deck Cocktails, and restricts avatars strictly to currently eligible High-Rater Comment authors (`REV-002 [D5]`).
- Short-circuits matching immutable `ETag`s with `304 Not Modified` (zero R2 reads); streams `200 OK` WebP bodies directly from `MediaBlobStore.getStream` with zero full-file RAM buffering, `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `X-Content-Type-Options: nosniff`, and `X-Robots-Tag: noindex, nofollow`.

### 5. Transactional Deletion Outbox & Orphan Sweeper (`ADR-003`)
- Exposes `enqueueMediaDeletions(tx, objectKeys[])` and `triggerOutboxDrain()` inside `CTR-007` so `CMP-001` and `CMP-002` enqueue deleted derivative keys into PostgreSQL's `media_deletion_outbox` inside the same ACID transaction as single Cocktail Photo deletion, Cocktail cascade deletion, or avatar refresh/User Profile purge (`REV-002 [D6]`).
- Runs immediate post-commit best-effort `MediaBlobStore.delete` via `triggerOutboxDrain()` (clearing confirmed outbox rows), backed by a lightweight periodic outbox retry sweep and a `24-hour`-grace bucket reconciliation sweeper (reclaiming any unreferenced keys under `cocktails/` or `avatars/` older than `24 hours` without racing in-flight uploads).

### 6. Two-Layer Open-Format Portable Export & Folded Co-Host Export UI (`NFR-004`, `ADR-001`)
- **Primary Export (`CTR-007` `POST /api/v1/admin/export`):** Restricted strictly to authenticated **`COHOST_BROWSER`** sessions (aligning with `ADR-001` §6, `ACT-003`, and `FLW-005`; `API Tokens` receive `403 API_TOKEN_ACTION_FORBIDDEN`), guarded by an in-process `<= 2 exports / 15 min` rate-limit bucket (emitting `X-RateLimit-*` and `Retry-After`) and `max 1` concurrent export stream per server instance. Reads allowlisted in-process export projections from `CTR-002`, `CTR-003`, `CTR-005`, and `CTR-006` and streams a standard `.tar.gz` archive containing `data.json` (`userProfiles[]` with `googleSub` and zero `verifiedEmail` so returning Google users after restore bind to their restored profile and cannot bypass restored `reviewHides[]`, `canonicalIngredients[]`, `stockedBottles[]`, `cocktails[]`, `recipeItems[]`, `cocktailPhotos[]`, `reviews[]`, `reviewHides[]`, `promotionModeSettings`, and `promotionCocktailOverrides[]`) and `media/cocktails/...` + `media/avatars/...` hashed on the fly, writing **`manifest.json`** (`home-bar-export/v1`, UTC timestamp, entity counts, SHA-256 checksums) as the **final** member of the `.tar.gz` stream to keep export RAM flat within `ADR-001`'s `512 MB` container budget. **Strictly excludes** all House Code secrets, Access Epoch keys, OAuth tokens, guest and Co-Host email addresses (`0` emails), Guest Pass/Co-Host/Promotion Display Session credentials, Pairing Codes, and API Token secrets/hashes (`ADR-001`, `ADR-002`).
- **Secondary Escape Hatch (`ADR-001`):** Maintains the operator CLI script `scripts/backup-raw.sh` in `home-bar-app` that runs `pg_dump --table=...` **only** for pure non-PII domain tables (`cocktails`, `recipe_items`, `cocktail_photos`, `canonical_ingredients`, `stocked_bottles`, `reviews`, `review_hides`, `promotion_mode_settings`, `promotion_cocktail_overrides`) AND exports `user_profiles` via a column-filtered SQL projection `COPY (SELECT id, google_sub, display_name, avatar_hash16, created_at, updated_at FROM user_profiles) TO STDOUT`—**omitting `verified_email`** so foreign keys remain valid with **zero email leakage**—alongside an S3/R2 `media/` sync for offline recovery.
- **Folded Co-Host Backup Export UI Action:** Provides a Co-Host admin panel control triggering `POST /api/v1/admin/export` (with an explicit private-backup warning reminding hosts that archives include reviewer display names and avatar copies and must be stored securely per `NFR-004`), preventing duplicate clicks while streaming and surfacing retryable errors cleanly.

## Tech Stack & Runtime

- **Language / Framework:** TypeScript (`strict`), Next.js App Router Route Handlers (strictly `/api/v1/media/*` and `/api/v1/admin/export`), internal in-process media/outbox service module invoked by `CMP-001` and `CMP-002`, React 19 + Tailwind CSS (Co-Host Backup Export UI action), **`sharp`** (`libvips` compiled with `libheif` for HEIC/HEIF), `@aws-sdk/client-s3`, streaming `tar` + Node.js `zlib.createGzip()`, Zod (`ADR-001`, `ADR-003`).
- **Data Store:** Private **Cloudflare R2** bucket (S3-compatible API) for immutable WebP media blobs; Railway Managed **PostgreSQL 16+** via Drizzle ORM for operational `media_deletion_outbox` (`ADR-001`, `ADR-003`).
- **Deployment Unit:** Home Bar containerized full-stack monolith (`home-bar-app`, `node:22-slim` OCI container with `libvips` + `libheif`, `>= 512 MB` RAM on Railway Hobby; startup/CI check verifies HEIC decode capability per `ADR-003`).

## Interfaces

- **Exposes:**
  - `CTR-007` (*Gated Media and Backup Export API*):
    - **External HTTP routes (strictly):** gated media streaming (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`) and `COHOST_BROWSER`-only streaming portable backup export (`POST /api/v1/admin/export`).
    - **In-process media processing & outbox service contract:** `processAndUploadCocktailPhoto(cocktailId, photoId, fileStream)` (consumed by `CMP-002` / `CTR-004`), `ingestGoogleAvatar(userId, pictureUrl)` (consumed by `CMP-001` / `CTR-001`–`CTR-002`, running outside DB transactions), `enqueueMediaDeletions(tx, objectKeys[])`, and `triggerOutboxDrain()` (consumed by `CMP-001` and `CMP-002`).
- **Consumes:**
  - `CTR-002` (*Guest Access, Auth, Pairing, and API Token API*): Server-side in-process auth and scope verification middleware (`hb_guest_pass` + `accessEpoch`, `hb_identity` + `COHOST_ALLOWLIST`, `hb_display` auth-before-scope check, `Authorization: Bearer` `API Token` validation + `5m`-throttled `last_used_at` updates, `Origin`/`Referer` CSRF verification), plus allowlisted `userProfiles[]` export projection (omitting `verifiedEmail`).
  - `CTR-003` (*Catalog Viewer and Search API*): In-process catalog/inventory read & export projections (`CocktailPhoto` metadata & Hero Photo lookup, live `isMakeable` evaluation for `hb_display` media scoping, and allowlisted `cocktails[]`, `recipeItems[]`, `cocktailPhotos[]`, `canonicalIngredients[]`, and `stockedBottles[]` export projections).
  - `CTR-005` (*Reviews and Moderation API*): In-process review read & export projections (author `visible` Review check for Guest Pass / `read`+ avatar gating, eligible `>= 4.0`-star High-Rater Comment author lookup for `hb_display` avatar gating, and allowlisted `reviews[]` and `reviewHides[]` export projections).
  - `CTR-006` (*Promotion Deck, Check-In, and Settings API*): In-process Promotion Mode eligibility & export projections (`excluded` override lookup for `hb_display` media scoping, and allowlisted `promotionModeSettings` and `promotionCocktailOverrides[]` export projections).

## Owned Data & State

`CMP-005` owns **no domain model (`DOM`) entity** (avoiding ownership overlap with `DOM-001` `UserProfile` under `CMP-001` and `DOM-003` `CocktailPhoto` under `CMP-002`). It exclusively owns the following operational storage and reliability state:

- **Private Media Object Store (`MediaBlobStore` / Cloudflare R2):** All immutable WebP objects under `cocktails/` and `avatars/`.
- **Operational Deletion Queue (`media_deletion_outbox` PostgreSQL table):** Tracks `(id, object_key, created_at, attempts, last_error, next_retry_at)` for durable post-commit blob deletion and retry (`ADR-003`).
- **In-Process Concurrency Semaphores:** Bounded transform semaphore (`max 2` concurrent `sharp` jobs) and bounded export lock (`max 1` concurrent `.tar.gz` backup stream).

## Failure Modes & Resilience

| Dependency / Failure | Expected Behavior | Fallback / Retry Policy |
| :--- | :--- | :--- |
| **Cloudflare R2 unreachable or timeout during `processAndUploadCocktailPhoto`** | `processAndUploadCocktailPhoto` throws before `CMP-002` commits any `CocktailPhoto` DB row; best-effort `delete` cleans up any partial variants already uploaded. | `CMP-002` (`CTR-004`) returns `503 SERVICE_UNAVAILABLE` (`retryable: true`); any un-deleted orphan object is reclaimed after the `24h` grace window by the orphan sweeper (`ADR-003`). |
| **`CMP-002` PostgreSQL commit fails after R2 derivative upload** | `CMP-002` transaction aborts cleanly with zero dangling DB references. | `CMP-002` invokes immediate best-effort `MediaBlobStore.delete` rollback for all 3 uploaded keys and returns `503 SERVICE_UNAVAILABLE` (`retryable: true`); orphan sweeper serves as safety net. |
| **Unsupported MIME type, HEIC decode failure, corrupt image, or `> 10 MB` / `> 40 MP` file** | `processAndUploadCocktailPhoto` rejects before storing any object or returning metadata to `CMP-002` (`NFR-002`). | Throws typed service errors mapped by `CTR-004` to non-retryable `413 PAYLOAD_TOO_LARGE` (`> 10 MB`), `415 UNSUPPORTED_MEDIA_TYPE` (disallowed magic bytes), or `422 VALIDATION_ERROR` (corrupt stream or dimension/pixel-count bomb). |
| **In-process `sharp` semaphore saturated (`2` active transforms)** | Protect `512 MB` container from OOM crashes (`ADR-001`, `ADR-003`). | Queue briefly up to `3s`; if still busy, throw `503 SERVICE_UNAVAILABLE` (`Retry-After: 5`, `retryable: true`) surfaced directly by `CTR-004` (`CMP-002` enforces the `10 uploads/min` `429` bucket). |
| **Cloudflare R2 unreachable during gated media `GET`** | Auth passes, `If-None-Match` does not match, R2 stream open fails. | Return `503 SERVICE_UNAVAILABLE` (`Cache-Control: no-store`, `retryable: true`); browsers/displays with fresh private cache or `homebar-promo-media-v1` keep rendering cached images seamlessly. |
| **Post-commit R2 `DeleteObject` fails during photo/Cocktail/avatar deletion** | Domain deletion still succeeds atomically; `media_deletion_outbox` row remains queued (`ADR-003`). | `triggerOutboxDrain()` and periodic outbox sweeper retry idempotent `DeleteObject` with exponential backoff until confirmed; `24h`-grace bucket sweeper acts as defense-in-depth. |
| **Google avatar fetch fails, times out (`> 2s` connect / `> 5s` total), exceeds `2 MB`, or fails SSRF allowlist** | Never blocks or fails Google OIDC sign-in (`EXT-001`, `ADR-003`); runs outside DB transaction. | Log warning with `requestId`; return failure/`null` to `CMP-001` so it retains any previously stored Home Bar avatar copy or keeps `avatarHash16 = null` (rendered as a clean initials badge). |
| **Concurrent portable backup export requested while a stream is already active or quota exceeded** | Protect container memory and R2/DB I/O during party traffic. | Reject second concurrent request with `503 SERVICE_UNAVAILABLE` (`Retry-After: 30`, `retryable: true`) without interrupting the active export; enforce in-process `<= 2 exports / 15 min` per Co-Host (`429 RATE_LIMITED` + `X-RateLimit-*` + `Retry-After`). |
| **R2 object read or DB query fails mid-stream during `POST /api/v1/admin/export`** | Do not emit a silently truncated archive that looks valid. | Abort the HTTP response stream immediately (resetting transfer before gzip trailer/EOF so clients detect corruption) and log full diagnostics with `requestId`; Co-Host/operator retries `POST /api/v1/admin/export` or uses `scripts/backup-raw.sh` (`ADR-001`). |
