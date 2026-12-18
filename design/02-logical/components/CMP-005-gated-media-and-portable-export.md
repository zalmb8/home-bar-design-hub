---
id: CMP-005
type: cmp
title: "Gated Media and Portable Export"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
repos: [home-bar-app]
links:
  parent: [SYS-001]
  consumes: [CTR-002]
  exposes: [CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CMP-005: Gated Media and Portable Export

## Purpose & Boundaries

`CMP-005` owns Home Bar's private media storage adapter (`MediaBlobStore`), synchronous bounded-concurrency image validation and WebP derivative processing pipeline (`sharp` with `libvips` + `libheif`), SSRF-safe Home Bar-held Google reviewer avatar ingestion helper, same-origin authenticated media streaming routes, transactional deletion outbox and orphan blob sweeper, and the two-layer open-format portable backup export subsystem (including the folded Co-Host Backup Export UI action), implementing `ADR-001`, `ADR-003`, `NFR-001`, `NFR-002`, and `NFR-004`.

**Explicitly Out of Scope (Owned by Sibling Components):**
- `CMP-005` does **not** own OIDC login flows, session/token verification logic, or `UserProfile` identity persistence (`CMP-001` / `CTR-002` / `DOM-001` / `DOM-002`)—it delegates request authentication to `CMP-001` and exposes an in-process avatar ingestion helper called by `CMP-001` during Google sign-in.
- `CMP-005` does **not** own the `Cocktail`, `RecipeItem`, or `CocktailPhoto` domain aggregate (`DOM-003` under `CMP-002`) or `Makeable` inventory state (`DOM-004`), though it coordinates with `CMP-002`'s transactional `CocktailPhoto` repository during upload/delete to preserve `Hero Photo` invariants (`REV-002 [D1]`).
- `CMP-005` does **not** own `Review` persistence (`DOM-005` under `CMP-003`) or `PromotionModeSettings` (`DOM-006` under `CMP-004`); portable exports read those tables strictly via allowlisted read-only projections.

## Responsibilities

### 1. Private Object Storage (`MediaBlobStore`)
- Encapsulates object storage behind a provider-agnostic `MediaBlobStore` interface (`put`, `getStream`, `delete`, `listPrefix`) with two adapters (`ADR-003`):
  - **Production adapter:** Private **Cloudflare R2** bucket via `@aws-sdk/client-s3` (public `r2.dev` subdomain disabled, zero public bucket policies or ACLs, `$0/month` within R2's 10 GB free tier per `ADR-001` / `ADR-003`).
  - **Development / test / self-hosted adapter:** Local filesystem or local S3-compatible emulator behind the exact same interface and key layout.
- Enforces **derivatives-only storage at rest** (raw phone camera uploads are processed in memory and discarded after derivative generation so zero raw EXIF/GPS files persist) using immutable deterministic keys (`ADR-003`):
  - Cocktail Photo derivatives: `cocktails/{cocktailId}/{photoId}/{variant}.webp` (`variant` ∈ `thumb`, `detail`, `display`).
  - Home Bar-held reviewer avatars: `avatars/{userId}/{avatarHash16}.webp` (16-char lowercase hex SHA-256 prefix of processed WebP bytes).

### 2. Synchronous Bounded-Concurrency Cocktail Photo Pipeline (`NFR-002`, `ADR-003`, `REV-004 [D4]`)
- Accepts `multipart/form-data` binary uploads up to **`10 MB`** (`10,485,760` bytes) enforced at both the HTTP body-limit layer and validator (`413 PAYLOAD_TOO_LARGE`).
- Verifies file type strictly via **magic-byte inspection** + full decoder validation—accepting JPEG (`FF D8 FF`), PNG (`89 50 4E 47 0D 0A 1A 0A`), still WebP (`RIFF....WEBP`), and HEIC/HEIF (`ftyp` brands `heic`, `heix`, `mif1`, `msf1`, `hevc`); rejecting SVG, animated GIF/WebP/APNG, PDF, TIFF, BMP, and non-image binaries (`415 UNSUPPORTED_MEDIA_TYPE`) or corrupt image streams (`422 VALIDATION_ERROR`).
- Guards container memory (`512 MB` budget per `ADR-001`) with pre-decode header dimension checks (`width > 0`, `height > 0`, max edge `<= 10,000 px`, max pixels `<= 40,000,000`) and a per-process **bounded concurrency semaphore (`max 2` concurrent transforms)** paired with the `10 uploads/min` rate-limit bucket (`ADR-004`).
- Applies EXIF `Orientation` upright rotation, converts color space to standard **sRGB**, strips **100%** of EXIF/GPS/IPTC/XMP metadata, and encodes three aspect-preserving WebP variants (`fit: inside`, no upscaling) with adaptive quality step-down (`ADR-003`):
  - `thumb`: max `640 × 640`, quality `78` (step-down to `65`) → target **`<= 150 KB`** (`NFR-002`).
  - `detail`: max `1200 × 1200`, quality `82` (step-down to `72`) → target **`<= 300 KB`**.
  - `display`: max `2048 × 2048`, quality `82` (step-down to `70`) → target **`<= 600 KB`** (`NFR-002`, `NFR-003`).
- Uploads all 3 derivatives to `MediaBlobStore`, commits `CocktailPhoto` metadata (`width`, `height`, `byteSize`, `mimeType: "image/webp"`, `isHero`, `displayOrder`) in PostgreSQL, and runs immediate best-effort blob deletion rollback if either storage upload or DB commit fails.

### 3. SSRF-Safe Google Reviewer Avatar Ingestion Helper (`NFR-001`, `EXT-001`, `ADR-003`)
- Invoked in-process by `CMP-001` during Google OIDC sign-in callbacks whenever a `picture` claim is present so guest phones and Promotion Mode displays never load profile images from Google directly (`REV-002 [G5]`):
  - Validates URL strictly: `https` scheme, default port `443`, no embedded userinfo, hostname matching `^lh[3-6]\.googleusercontent\.com$`, rejects IP literals and private/loopback/link-local DNS resolutions, disables redirects (or allows max `1` hop with full re-validation).
  - Enforces `<= 2s` connect timeout, `<= 5s` total transfer timeout, streaming `<= 2 MB` cap, magic-byte validation (JPEG/PNG/WebP), and `<= 4096 × 4096` dimensions.
  - Strips metadata, converts to sRGB, renders exact `128 × 128` (`fit: cover`, centered crop) WebP `avatar` derivative (quality `80`, **`<= 25 KB`**), and computes `avatarHash16`.
  - Deduplicates writes: skips R2 write if `avatarHash16` matches the user's current `UserProfile.avatarHash16`; otherwise writes the new key, updates `UserProfile`, and enqueues the superseded avatar key into `media_deletion_outbox`.
  - Never aborts sign-in on fetch/decode failure: retains any previous Home Bar-held copy or falls back cleanly to `avatarHash16 = null` (rendered as an initials badge).

### 4. Same-Origin Authenticated Media Streaming (`REV-004 [D2]`, `REV-002 [D5]`)
- Serves `GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}` uniformly for browser cookies (`hb_guest_pass`, `hb_identity`, `hb_display`) and `Authorization: Bearer` `API Tokens` (`read`+).
- Evaluates authentication and per-caller eligibility scoping **strictly before** `If-None-Match` (`ETag`) checks or R2 reads—enforcing `401 DISPLAY_SESSION_*` before `403 FORBIDDEN_SCOPE` for `Promotion Display Sessions` (`REV-002 [D5]`, limiting displays strictly to Hero Photos of currently eligible Promotion Deck Cocktails and avatars of currently eligible High-Rater Comment authors).
- Short-circuits matching immutable `ETag`s with `304 Not Modified` (zero R2 reads); streams `200 OK` WebP bodies directly from `MediaBlobStore.getStream` with zero full-file RAM buffering, `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `X-Content-Type-Options: nosniff`, and `X-Robots-Tag: noindex, nofollow`.

### 5. Transactional Deletion Outbox & Orphan Sweeper (`ADR-003`)
- Enqueues deleted derivative keys into PostgreSQL's `media_deletion_outbox` inside the same ACID transaction as single Cocktail Photo deletion, Cocktail cascade deletion, or avatar refresh/User Profile deletion (`REV-002 [D6]`).
- Runs immediate post-commit best-effort `MediaBlobStore.delete` (clearing confirmed outbox rows), backed by a lightweight periodic outbox retry sweep and a `24-hour`-grace bucket reconciliation sweeper (reclaiming any unreferenced keys under `cocktails/` or `avatars/` older than `24 hours` without racing in-flight uploads).

### 6. Two-Layer Open-Format Portable Export & Folded Co-Host Export UI (`NFR-004`, `ADR-001`)
- **Primary Export (`CTR-007` `POST /api/v1/admin/export`):** Streams a standard `.tar.gz` archive containing `manifest.json` (`home-bar-export/v1`, UTC timestamp, entity counts, SHA-256 checksums), an allowlisted explicit projection `data.json` (Cocktails, Recipe Items, Cocktail Photo metadata, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Promotion Mode Settings & Overrides, visible and hidden Reviews with opaque `userId`, `displayName`, relative `avatarPath`, and retained per-(user, Cocktail) moderation hides), plus `media/cocktails/...` and `media/avatars/...`. **Strictly excludes** all House Code secrets, Access Epoch keys, OAuth tokens, guest and Co-Host email addresses (`0` emails), Guest Pass/Co-Host/Promotion Display Session credentials, Pairing Codes, and API Token secrets/hashes (`ADR-001`, `ADR-002`). Bounded to `max 1` concurrent export stream per server instance to protect container RAM.
- **Secondary Escape Hatch (`ADR-001`):** Maintains the operator CLI script `scripts/backup-raw.sh` in `home-bar-app` performing an allowlisted `pg_dump --table=...` (omitting all auth/secret tables) alongside an S3/R2 `media/` sync for offline recovery.
- **Folded Co-Host Backup Export UI Action:** Provides a Co-Host admin panel control triggering `POST /api/v1/admin/export` (with an explicit private-backup warning reminding hosts that archives include reviewer display names and avatar copies and must be stored securely per `NFR-004`), preventing duplicate clicks while streaming and surfacing retryable errors cleanly.

## Tech Stack & Runtime

- **Language / Framework:** TypeScript (`strict`), Next.js App Router Route Handlers (`/api/v1/cocktails/*/photos*`, `/api/v1/media/*`, `/api/v1/admin/export`), React 19 + Tailwind CSS (Co-Host Backup Export UI action), **`sharp`** (`libvips` compiled with `libheif` for HEIC/HEIF), `@aws-sdk/client-s3`, streaming `tar` + Node.js `zlib.createGzip()`, Zod (`ADR-001`, `ADR-003`).
- **Data Store:** Private **Cloudflare R2** bucket (S3-compatible API) for immutable WebP media blobs; Railway Managed **PostgreSQL 16+** via Drizzle ORM for operational `media_deletion_outbox` and read-only allowlisted export queries (`ADR-001`, `ADR-003`).
- **Deployment Unit:** Home Bar containerized full-stack monolith (`home-bar-app`, `node:22-slim` OCI container with `libvips` + `libheif`, `>= 512 MB` RAM on Railway Hobby; startup/CI check verifies HEIC decode capability per `ADR-003`).

## Interfaces

- **Exposes:**
  - `CTR-007` (*Gated Media and Backup Export API*): Cocktail Photo upload & delete (`POST`/`DELETE /api/v1/cocktails/{cocktailId}/photos*`), gated media streaming (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`), and streaming portable backup export (`POST /api/v1/admin/export`).
  - Internal in-process service helpers within the monolith: `ingestGoogleAvatar(userId, pictureUrl)` (called by `CMP-001` on Google OIDC callback) and `enqueueMediaDeletions(tx, keys[])` (called inside `CMP-001` and `CMP-002` transactions for avatar refresh/profile delete and Cocktail cascade delete).
- **Consumes:**
  - `CTR-002` (*Guest Access, Auth, Pairing, and API Token API*): Server-side in-process auth and scope verification middleware (`hb_guest_pass` + `accessEpoch`, `hb_identity` + `COHOST_ALLOWLIST`, `hb_display` auth-before-scope check, `Authorization: Bearer` `API Token` validation + `5m`-throttled `last_used_at` updates, and `Origin`/`Referer` CSRF verification).

## Owned Data & State

`CMP-005` owns **no domain model (`DOM`) entity** (avoiding ownership overlap with `DOM-001` `UserProfile` under `CMP-001` and `DOM-003` `CocktailPhoto` under `CMP-002`). It exclusively owns the following operational storage and reliability state:

- **Private Media Object Store (`MediaBlobStore` / Cloudflare R2):** All immutable WebP objects under `cocktails/` and `avatars/`.
- **Operational Deletion Queue (`media_deletion_outbox` PostgreSQL table):** Tracks `(id, object_key, created_at, attempts, last_error, next_retry_at)` for durable post-commit blob deletion and retry (`ADR-003`).
- **In-Process Concurrency Semaphores:** Bounded transform semaphore (`max 2` concurrent `sharp` jobs) and bounded export lock (`max 1` concurrent `.tar.gz` backup stream).

## Failure Modes & Resilience

| Dependency / Failure | Expected Behavior | Fallback / Retry Policy |
| :--- | :--- | :--- |
| **Cloudflare R2 unreachable or timeout during photo upload** | No `CocktailPhoto` DB row is committed; best-effort `delete` cleans up any partial variants already uploaded. | Return `503 SERVICE_UNAVAILABLE` (`retryable: true`); any un-deleted orphan object is reclaimed after the `24h` grace window by the orphan sweeper (`ADR-003`). |
| **PostgreSQL commit fails after R2 derivative upload** | Transaction aborts cleanly with zero dangling DB references. | Immediately invoke best-effort `MediaBlobStore.delete` for all 3 uploaded keys; return `503 SERVICE_UNAVAILABLE` (`retryable: true`); orphan sweeper serves as safety net. |
| **Unsupported MIME type, HEIC decode failure, corrupt image, or `> 10 MB` / `> 40 MP` file** | Reject before storing any object or mutating `CocktailPhoto` rows (`NFR-002`). | Return non-retryable `413 PAYLOAD_TOO_LARGE` (`> 10 MB`), `415 UNSUPPORTED_MEDIA_TYPE` (disallowed magic bytes), or `422 VALIDATION_ERROR` (corrupt stream or dimension/pixel-count bomb). |
| **In-process `sharp` semaphore saturated (`2` active transforms) or upload burst (`> 10/min`)** | Protect `512 MB` container from OOM crashes (`ADR-001`, `ADR-003`). | Queue briefly up to `3s`; if still busy, return `503 SERVICE_UNAVAILABLE` (`Retry-After: 5`, `retryable: true`). Rate-limit excess returns `429 RATE_LIMITED` (`Retry-After`, `retryable: true`). |
| **Cloudflare R2 unreachable during gated media `GET`** | Auth passes, `If-None-Match` does not match, R2 stream open fails. | Return `503 SERVICE_UNAVAILABLE` (`Cache-Control: no-store`, `retryable: true`); browsers/displays with fresh private cache or `homebar-promo-media-v1` keep rendering cached images seamlessly. |
| **Post-commit R2 `DeleteObject` fails during photo/Cocktail/avatar deletion** | Domain deletion still succeeds atomically; `media_deletion_outbox` row remains queued (`ADR-003`). | Periodic outbox sweeper retries idempotent `DeleteObject` with exponential backoff until confirmed; `24h`-grace bucket sweeper acts as defense-in-depth. |
| **Google avatar fetch fails, times out (`> 2s` connect / `> 5s` total), exceeds `2 MB`, or fails SSRF allowlist** | Never blocks or fails Google OIDC sign-in (`EXT-001`, `ADR-003`). | Log warning with `requestId`; retain previously stored Home Bar avatar copy if one exists, otherwise keep `avatarHash16 = null` so Catalog Reviews and Promotion Mode render a clean initials badge. |
| **Concurrent portable backup export requested while a stream is already active** | Protect container memory and R2/DB I/O during party traffic. | Reject second request with `503 SERVICE_UNAVAILABLE` (`Retry-After: 30`, `retryable: true`) without interrupting the active export; enforce `<= 2 exports / 15 min` (`429 RATE_LIMITED`). |
| **R2 object read or DB query fails mid-stream during `POST /api/v1/admin/export`** | Do not emit a silently truncated archive that looks valid. | Abort the HTTP response stream immediately (resetting transfer before gzip trailer/EOF so clients detect corruption) and log full diagnostics with `requestId`; Co-Host/operator retries `POST /api/v1/admin/export` or uses `scripts/backup-raw.sh` (`ADR-001`). |
