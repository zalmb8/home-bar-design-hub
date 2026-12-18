---
id: ADR-003
type: adr
title: "Media Storage, Image Processing Pipeline, and Gated Delivery"
altitude: logical
status: accepted
owner: "@zalmb8"
updated: 2026-12-18
links:
  informed_by: [RFC-001]
---

# ADR-003: Media Storage, Image Processing Pipeline, and Gated Delivery

## Context
Home Bar is a private, single-household cocktail catalog and Promotion Mode display application running on a personal-tier hosting budget (`$0–$15/month`, `NFR-004`) with `< 500` Cocktails and `< 50` concurrent guests. Its media subsystem spans four distinct requirements established across Foundations (`NFR-001`–`NFR-004`) and 10,000' Context (`EXT-001`, `FLW-001`–`FLW-005`, `REV-002 [G5]`, `REV-004 [D2]`):

1. **Zero Public Media Exposure (`NFR-001`):** Every **Cocktail Photo** (all variants) and every Home Bar-held reviewer avatar copy must be served strictly behind **Guest Access**—accessible only to an active 24-hour **Guest Pass**, an authenticated **Household Co-Host** session, a valid **API Token** (`read`+), or (strictly for Promotion Mode **Hero Photos** and eligible **High-Rater Comment** reviewer avatars) a paired **Promotion Display Session**. Public object-storage URLs and shared CDN caches are forbidden.
2. **Mobile-First & Large-Screen Media Performance (`NFR-002`, `NFR-003`):** **Household Co-Hosts** (`FLW-001`) and `write`+ **API Clients** (`FLW-005`) upload raw phone camera images (including iPhone HEIC/HEIF) up to `10 MB`, which must be validated, stripped of metadata, and transformed into fast mobile thumbnails (`<= 150 KB` target for `< 2.0s` 4G LCP), detail views, and sharp HD/4K Promotion Mode display images (`<= 600 KB` target).
3. **Home Bar-Held Google Reviewer Avatars (`NFR-001`, `EXT-001`, `REV-002 [G5]`):** Reviewer avatars are fetched from Google (`EXT-001`) only during server-side OIDC sign-in, copied into Home Bar storage, and served behind Guest Access so guest phones and unattended Promotion Mode TVs/tablets never make direct image requests to Google.
4. **Programmatic Client Delivery & Data Portability (`NFR-004`, `RFC-001`, `REV-004 [D2]`):** Gated Cocktail Photos must be delivered cleanly to non-browser **API Clients** (`ACT-003`) as well as browsers and TV displays, and all stored Cocktail Photos and reviewer avatar copies must remain straightforward to bulk-export without vendor lock-in.

This ADR locks the logical media storage topology, upload validation and image-processing pipeline, reviewer avatar caching pipeline, gated HTTP delivery and caching strategy (resolving the media delivery portion of `REV-004 [D2]`), and blob cleanup/orphan-handling rules.

## Decision Drivers
- **Privacy & Immediate Revocation (`NFR-001`):** Zero public bucket URLs, zero shared CDN caching, `X-Robots-Tag: noindex, nofollow`, zero EXIF/GPS metadata retained in stored photos, and immediate revocation on House Code rotation (`Access Epoch` bump), Promotion Display Session revocation, or API Token revocation.
- **Performance on Mobile & TV Displays (`NFR-002`, `NFR-003`):** Catalog card thumbnails `<= 150 KB`, Promotion Mode display images `<= 600 KB`, orientation-corrected sRGB output, and efficient private client caching (`Cache-Control: private` + `ETag`) without flicker or unbounded memory growth on 8+ hour unattended displays.
- **Personal-Tier Cost & Operational Simplicity (`NFR-004`):** Stay cleanly inside `$0–$15/month` total hosting cost alongside the web monolith and relational database (`ADR-001`), with zero separate queue/worker infrastructure and straightforward bulk export of photo and avatar files.
- **Uniform Multi-Caller Ergonomics (`RFC-001`, `REV-004 [D2]`):** Serve the same gated media endpoints seamlessly to browser cookie sessions (Guest Pass, Co-Host, Promotion Display Session) and `Authorization: Bearer` `API Clients`, while enforcing Promotion Display Session's narrow Hero-Photo-and-avatar read boundary (`REV-002 [D5]`).
- **Defense Against Untrusted Inputs & SSRF:** Protect a low-RAM personal-tier container against spoofed MIME types, decompression bombs, oversized uploads, and SSRF via OAuth `picture` URLs.

## Options Considered

### 1. Private Storage Topology (`NFR-001`, `NFR-004`)
1. **Option 1A — Private S3-Compatible Object Storage (Cloudflare R2 Primary Target) via a `MediaBlobStore` Abstraction (Chosen):**
   - **Pros:** Keeps the full-stack web monolith stateless (compatible with any managed container/PaaS host selected in `ADR-001` without volume-pinning or single-disk loss risk); Cloudflare R2's free tier (`10 GB` storage, `1M` Class A ops/mo, `10M` Class B ops/mo, `$0` egress) yields **`$0/month`** steady-state media cost at `< 500` Cocktails (`< 1.5 GB` total derivatives + avatars); standard S3 API avoids vendor lock-in (portable to AWS S3, Backblaze B2, Tigris, or self-hosted MinIO); bucket stays strictly private (no public policy, `r2.dev` disabled); trivial bulk export via streaming archive or `rclone`/`aws s3 sync`.
   - **Cons:** Adds one external managed storage account/bucket credential to deployment configuration and one intra-region HTTPS hop between the web monolith and object storage on cache misses.
2. **Option 1B — Local Persistent Volume Attached to the Web Monolith:**
   - **Pros:** Zero external object-storage account, lowest uncached read latency, direct filesystem `tar` backups.
   - **Cons:** Couples the monolith to a stateful single-host disk, breaking zero-downtime rolling deploys or ephemeral container platforms (e.g., Cloud Run, stateless PaaS tiers) and requiring manual disk snapshot automation to prevent single-volume data loss.
3. **Option 1C — Relational Database Binary `BYTEA` / `BLOB` Columns (Rejected):**
   - **Pros:** Single backup artifact and transactional blob deletion.
   - **Cons:** Bloats relational database storage and memory buffers (pushing free/hobby DB tiers past `500 MB–1 GB` limits quickly), degrades backup/restore speed, and ties binary streaming directly to DB connection pool slots.

### 2. Image Processing Execution Model (`NFR-002`, `NFR-004`)
1. **Option 2A — Synchronous In-Process Derivative Generation on Upload with Bounded Concurrency (Chosen):**
   - **Pros:** Zero extra infrastructure (no Redis/SQS queue or separate worker process), atomic upload semantics (when `POST` succeeds, all derivatives are immediately stored and ready for Catalog Viewer and Promotion Mode with zero `processing` placeholder states), trivial rollback on validation/encode failure, and ~`300–900 ms` total encode time per photo using `libvips` at household curation cadence.
   - **Cons:** Holds the upload HTTP request open for ~`0.5–1.5s` and requires a per-process concurrency semaphore (e.g., max `2` concurrent transforms) plus pixel-count caps to prevent memory spikes on small containers.
2. **Option 2B — Asynchronous Background Queue & Worker Pipeline (Rejected):**
   - **Pros:** Faster initial `202 Accepted` upload response and isolated worker memory.
   - **Cons:** Adds queue + worker hosting cost and operational complexity (`NFR-004`), forces Hero Photo and Promotion Mode eligibility (`conceptual-domain.md` Rules 6 & 8) to handle half-ready photo states, and complicates synchronous `API Client` curation scripts (`FLW-005`).

### 3. Gated Media Delivery Mechanism (`NFR-001`, `NFR-002`, `REV-004 [D2]`)
1. **Option 3A — Authenticated Same-Origin Server-Proxied Media Routes with Immutable Keys, `Cache-Control: private`, and `ETag` (Chosen):**
   - **Pros:** Enforces **immediate revocation** (`0` residual signed-URL window after House Code rotation, Promotion Display Session revocation, or API Token revocation per `NFR-001`); keeps the storage bucket completely private with zero storage-hostname leakage; works identically for browser `HttpOnly` cookies (Guest Pass, Co-Host, Promotion Display Session) and `API Client` `Authorization: Bearer` headers (`REV-004 [D2]`) without cross-origin redirect header issues; enforces strict per-caller scoping (limiting Promotion Display Sessions to eligible Hero Photos and High-Rater avatars); guarantees `X-Robots-Tag: noindex, nofollow` and `Cache-Control: private` on every response; and lets `If-None-Match` short-circuit with `304 Not Modified` after auth without hitting object storage.
   - **Cons:** Uncached image bytes stream through the web monolith process (negligible at `< 50` concurrent guests with WebP derivatives and private client caching, and zero-buffer streaming keeps memory overhead flat).
2. **Option 3B — Short-Lived Presigned Object-Storage URLs (`302` Redirect or Embedded Signed URLs) (Rejected):**
   - **Pros:** Offloads binary egress directly from the app server to object storage.
   - **Cons:** Creates a revocation gap where leaked signed URLs stay publicly readable until TTL expiry even after House Code rotation or display/token revocation; rotating query-string signatures bust browser and TV disk caches (hurting `NFR-002` mobile LCP and `NFR-003` display stability); complicates `API Client` fetch flows (`REV-004 [D2]`) when signed URLs expire inside cached JSON responses or redirect across origins; and weakens uniform `X-Robots-Tag` / `Cache-Control: private` enforcement.

## Decision

### 1. Private Object Storage Topology & Portability (`NFR-001`, `NFR-004`)
Home Bar stores all Cocktail Photo derivatives and reviewer avatar copies in a **strictly private S3-compatible object storage bucket** (targeting **Cloudflare R2** in production), accessed exclusively through an internal `MediaBlobStore` interface (`put`, `getStream`, `delete`, `listPrefix`) implemented by `CMP-005`.

- **Zero Public Exposure:** Public bucket policies, public ACLs, custom public domains, and `r2.dev` public endpoints are disabled. Only the Home Bar server holds scoped read/write/delete credentials via deployment environment configuration.
- **Local Development & Adapter Portability:** Local development and automated tests use either a local filesystem adapter or a local S3-compatible emulator behind the same `MediaBlobStore` interface. If `ADR-001` or a future self-hosted deployment prefers a local persistent volume on a single host, the same interface supports a local-disk adapter without changing any contract, key layout, or delivery route.
- **Derivatives-Only Storage at Rest:** Raw uploaded phone camera files are processed in memory and discarded after derivative generation; only stripped, normalized WebP derivatives are persisted. This eliminates raw EXIF/GPS exposure at rest and minimizes storage and backup size.
- **Immutable Deterministic Key Layout:** Every persisted media object uses an immutable key (updating or replacing media always mints a new identifier/version rather than overwriting in place):
  - Cocktail Photo derivatives: `cocktails/{cocktail_id}/{photo_id}/{variant}.webp` (where `photo_id` is a server-generated UUID and `variant` is `thumb`, `detail`, or `display`).
  - Reviewer avatar copies: `avatars/{user_id}/{avatar_hash16}.webp` (where `avatar_hash16` is the first 16 lowercase hex characters of the SHA-256 digest of the processed `128 × 128` WebP bytes).
- **Expected Personal-Tier Cost (`NFR-004`):** At upper-bound household scale (`500` Cocktails × `3` photos average = `1,500` photos × ~`0.8 MB` combined derivatives = ~`1.2 GB`, plus `500` reviewer avatars × ~`15 KB` = ~`7.5 MB`), total storage stays **`< 1.5 GB`** (well inside Cloudflare R2's `10 GB` free tier). Steady-state traffic (`< 50` concurrent party guests) consumes `< 1%` of R2's free `1M` Class A / `10M` Class B monthly operations with `$0` egress, resulting in **`$0.00/month`** steady-state media storage cost (and `< $1/month` even on paid S3 fallback tiers).
- **Bulk Export & Portability (`NFR-004`):** `CMP-005` / `CTR-007` produces portable backup archives (streaming `.tar.gz` or `.zip`) containing the relational data export alongside a `media/` directory mirroring the exact object keys (`media/cocktails/...` and `media/avatars/...`). Operators can also snapshot the bucket directly via standard S3 tooling (`rclone sync` / `aws s3 sync`). Portable exports include reviewer display names and Home Bar-held avatar copies (never email addresses) and exclude all ephemeral secrets, OAuth tokens, House Code secrets, Promotion Display Session credentials, and API Token secrets/hashes; exports must be stored as private backups.

### 2. Upload Validation & Derivative Processing Pipeline (`NFR-002`)
All Cocktail Photo uploads—whether from a **Household Co-Host** browser (`FLW-001`) or a `write`+ **API Client** (`FLW-005`)—flow through the same server-side validation and synchronous in-process transformation pipeline in `CMP-005`:

1. **Transport & Size Cap Enforcement:**
   - Uploads are submitted as `multipart/form-data` binary payloads (reconciled with `ADR-004` / `REV-004 [D4]` to avoid Base64 bloat).
   - Enforce a hard **`10 MB`** (`10,485,760` bytes) per-photo limit at both the HTTP server body-limit layer and the upload validator; reject larger payloads immediately with `413 Payload Too Large` before full buffering.
2. **Magic-Byte MIME Verification & Format Policy:**
   - Never trust client filenames or `Content-Type` headers. Inspect leading magic bytes and validate full decode integrity via the image decoder.
   - **Accepted input formats:** JPEG (`FF D8 FF`), PNG (`89 50 4E 47 0D 0A 1A 0A`), WebP (`RIFF....WEBP`, still frames only), and HEIC/HEIF (ISO BMFF `ftyp` box with HEIC/HEIF brands such as `heic`, `heix`, `mif1`, `msf1`, `hevc`).
   - **Rejected input formats:** SVG, animated GIF/WebP/APNG, PDF, TIFF, BMP, corrupted files, and non-image binaries → reject with `415 Unsupported Media Type` (or `422 Unprocessable Entity` for malformed/corrupted image streams, per `ADR-004` error taxonomy).
3. **Decompression-Bomb & Resource Guardrails:**
   - Read image header dimensions before full pixel decode; reject images with `0` width/height, `> 10,000 px` on any edge, or `> 40,000,000` total pixels (`40 MP`).
   - Guard in-process transforms with a bounded concurrency semaphore (`max 2` concurrent decode/encode jobs per server instance) so burst uploads cannot OOM a personal-tier container.
4. **Orientation Normalization, Color Space & Metadata Stripping:**
   - Apply the EXIF `Orientation` transform to rotate/flip pixel data upright **before** stripping metadata.
   - Convert color space to standard **sRGB** (preserving accurate colors from Apple Display P3 mobile photos).
   - Strip **100%** of EXIF, GPS, IPTC, XMP, camera metadata, and embedded thumbnails.
   - **HEIC/HEIF Conversion:** Server-side `libvips` compiled with `libheif` (e.g., `sharp` on Node.js or `pillow-heif` on Python, aligned with `ADR-001`) decodes HEIC/HEIF uniformly for both browser and `API Client` uploads; container startup/CI verification (`VER-XXX`) asserts HEIC decode support is active.
5. **Canonical Derivative Variants (WebP):**
   Standardize all generated derivatives on **WebP** (broad browser/mobile/smart-TV compatibility, fast low-RAM synchronous encoding compared to AVIF, and strong compression). Every Cocktail Photo produces three aspect-preserving variants (`fit: inside`, never upscaling smaller originals) plus one avatar variant for User Profiles:

   | Variant | Scope / Consumers | Bounding Box & Fit | Output Format & Quality | Target Payload |
   | :--- | :--- | :--- | :--- | :--- |
   | `thumb` | Mobile (`360px`–`430px`) and desktop Catalog Viewer cards, Co-Host gallery thumbnails (`FLW-002`) | Max `640 × 640` (`fit: inside`, no upscaling) | WebP (sRGB, stripped), quality `78` (adaptive step-down to `65` if `> 150 KB`) | `<= 150 KB` (`NFR-002`) |
   | `detail` | Cocktail detail page header and full-bleed gallery viewer on mobile/desktop (`FLW-002`) | Max `1200 × 1200` (`fit: inside`, no upscaling) | WebP (sRGB, stripped), quality `82` (adaptive step-down to `72` if `> 300 KB`) | `<= 300 KB` |
   | `display` | Promotion Mode HD/4K TV & tablet full-screen slides (`FLW-003`, `NFR-002`, `NFR-003`) | Max `2048 × 2048` (`fit: inside`, no upscaling) | WebP (sRGB, stripped), quality `82` (adaptive step-down to `70` if `> 600 KB`) | `<= 600 KB` (`NFR-002`) |
   | `avatar` | Reviewer avatars on Reviews (`FLW-002`) and Promotion Mode High-Rater Comments (`FLW-003`) | Exact `128 × 128` square (`fit: cover`, centered crop; `2×` Retina for `40–64 px` UI badges) | WebP (sRGB, stripped), quality `80` | `<= 25 KB` |

6. **Metadata Persistence for Layout Stability:** Persist each derivative's `width`, `height`, `byte_size`, and `mime_type` (`image/webp`) alongside `CocktailPhoto` in `DOM-003` so the mobile Catalog Viewer renders explicit aspect ratios (preventing layout shift) and applies `loading="lazy"` to below-the-fold cards (`NFR-002`).

### 3. Home Bar-Held Google Reviewer Avatar Copies (`NFR-001`, `EXT-001`, `REV-002 [G5]`)
To ensure guest devices and Promotion Mode TVs/tablets never load images from Google directly, `CMP-001` invokes `CMP-005`'s avatar ingestion helper during every Google OIDC sign-in callback when a `picture` claim is present:

- **SSRF-Safe Allowlisted Fetch:**
  - Require `https` scheme, default port `443`, no embedded userinfo, and a strict hostname allowlist matching Google's avatar CDN (`^lh[3-6]\.googleusercontent\.com$`). Reject IP literals, private/loopback/link-local DNS resolutions, and non-allowlisted hosts.
  - Disable HTTP redirects (or permit at most 1 hop with full re-validation of scheme, allowlist, and resolved non-private IP).
  - Enforce `<= 2s` connect timeout, `<= 5s` total transfer timeout, and a streaming `<= 2 MB` response body cap.
- **Validation & Deduplicated Refresh:**
  - Verify magic bytes (JPEG, PNG, or WebP) and `<= 4096 × 4096` pixel dimensions, strip metadata, normalize to sRGB, and generate the `128 × 128` WebP `avatar` derivative (`<= 25 KB`).
  - Hash the processed WebP bytes (`avatar_hash16`). If it matches the `User Profile`'s currently stored `avatar_hash16`, skip writing a duplicate object. Otherwise write `avatars/{user_id}/{avatar_hash16}.webp`, update `User Profile` atomically in the database, and enqueue the previous avatar key for cleanup.
- **Non-Blocking Degradation & Initials Fallback:**
  - Avatar fetch or decode failure must **never** abort Google sign-in. If a previous Home Bar-held copy exists, keep serving it until a future sign-in refreshes it. If the user has no `picture` claim or no stored copy, store `avatar_hash = null` and render a clean initials fallback badge across Catalog Reviews and Promotion Mode slides (`EXT-001`, `FLW-003`).
- **Zero Google URL Exposure:** API and HTML responses expose only Home Bar's gated avatar path (`/api/v1/media/avatars/{user_id}/{avatar_hash16}`) or `null`—never raw `googleusercontent.com` URLs.

### 4. Gated Media Delivery & Caching for Browsers, Displays, and `API Clients` (`NFR-001`, `NFR-002`, `REV-004 [D2]`)
This section resolves the media delivery portion of **`REV-004 [D2]`** uniformly across all callers. All media is served via **authenticated same-origin server-proxied routes** exposed by `CMP-005` / `CTR-007`:

- **Canonical Routes:**
  - `GET /api/v1/media/cocktails/{photo_id}/{variant}` (`variant` ∈ `thumb`, `detail`, `display`)
  - `GET /api/v1/media/avatars/{user_id}/{avatar_hash16}`
- **Per-Caller Authorization Matrix (Enforced Server-Side Before Any Cache Check or Blob Read):**

  | Caller Credential | Cocktail Photos (`thumb` / `detail` / `display`) | Reviewer Avatars (`avatar`) | Unauthenticated / Invalid / Scope Violation Response |
  | :--- | :--- | :--- | :--- |
  | **Unauthenticated** (or non-allowlisted Google user without an active Guest Pass) | Denied | Denied | `401 Unauthorized` (never HTML redirect on media routes; `NFR-001`) |
  | **Active `Guest Pass`** (`HttpOnly` cookie, valid TTL & current `Access Epoch`) | Allowed (all Cocktail Photos) | Allowed (avatars of authors with `>= 1` `visible` Review) | `401` on expired/epoch-mismatched pass; `404` if photo/avatar not found |
  | **Authenticated `Household Co-Host`** (allowlist verified per request, within max session lifetime) | Allowed (all Cocktail Photos) | Allowed (all stored avatars, including hidden-Review authors for moderation) | `401` on expired/revoked session; `403` if removed from allowlist |
  | **Paired `Promotion Display Session`** (active, not revoked, within 30-day check-in window) | **Hero Photos only** (`is_hero = true`) of currently eligible Promotion Deck Cocktails (`Makeable`, not excluded) | **Eligible High-Rater avatars only** (authors of currently `visible` `>= 4.0`-star non-empty Reviews on eligible Promotion Deck Cocktails) | `401 Unauthorized` (revoked/expired display error code → wipes display cache per `NFR-003`); `403 Forbidden` (distinct scope-violation error code per `REV-002 [D5]` / `ADR-004` for non-Hero photos or non-eligible avatars → does **not** wipe display) |
  | **Valid `API Token`** (`Authorization: Bearer <token>`, `read` / `write` / `admin` scope) | Allowed (all Cocktail Photos for `read`+) | Allowed for `visible`-Review authors (`read`+); also hidden-Review authors (`admin`) | `401 Unauthorized` on missing, expired, or revoked token (individual, in-app revoke-all, or deployment kill switch) |

- **Programmatic `API Client` Ergonomics (`REV-004 [D2]`):** Catalog, Cocktail, and Review JSON payloads return the same relative gated media paths (e.g., `/api/v1/media/cocktails/{photo_id}/detail`). An `API Client` (`ACT-003`) downloads binary image bytes directly from those paths using its standard `Authorization: Bearer <token>` header (`ADR-002`) with zero signed-URL expiration races and zero cross-origin redirects.
- **Exact HTTP Caching & Security Headers (`NFR-001`, `NFR-002`, `NFR-003`):**
  - Authorization **always** executes before evaluating `If-None-Match`. A revoked or unauthorized caller never receives `304 Not Modified`.
  - Because `photo_id` and `avatar_hash16` are immutable, the server derives a strong `ETag` directly from the verified database record (`ETag: "c-{photo_id}-{variant}"` or `ETag: "a-{avatar_hash16}"`). When `If-None-Match` matches after authorization passes, the server returns `304 Not Modified` immediately with **zero** object-storage read and zero bytes streamed.
  - Headers on `200 OK` and `304 Not Modified`:
    - `Cache-Control: private, max-age=900, must-revalidate` (permits fast private browser/client caching across a mobile browsing session for `< 2.0s` LCP while strictly blocking shared CDN/proxy caches and bounding un-revalidated private disk retention to 15 minutes)
    - `ETag: "<immutable-key-tag>"`
    - `Vary: Cookie, Authorization`
    - `Content-Type: image/webp` (on `200 OK`)
    - `Content-Disposition: inline`
    - `X-Content-Type-Options: nosniff`
    - `X-Robots-Tag: noindex, nofollow` (`NFR-001`)
  - Headers on `401`, `403`, and `404` responses:
    - `Cache-Control: no-store`
    - `X-Robots-Tag: noindex, nofollow`
  - **Streaming & Promotion Mode Client Memory Hygiene (`NFR-003`):** The server streams object-storage response bodies directly to the HTTP response without buffering full files in RAM. On Promotion Mode TVs/tablets, the display client (`CMP-004`) preloads the next slide's `display` Hero Photo and `avatar` assets into managed in-memory object URLs (or an app-owned Cache Storage bucket), revokes (`URL.revokeObjectURL`) images as slides leave the deck to guarantee flat memory across `>= 8 hours`, and immediately clears all cached media upon receiving a `401` revoked/expired display signal or reaching the 12-hour offline cutoff (`NFR-003`).

### 5. Cleanup & Orphan Handling
Home Bar pairs transactional database updates with a `media_deletion_outbox` table and a defense-in-depth orphan sweeper so storage never accumulates unbounded dead blobs and the database never exposes dangling photo references (`FLW-001`, `FLW-005`):

1. **Failed Upload Rollback:** `CMP-005` generates all three WebP derivatives in memory, uploads them to object storage, and then commits the `CocktailPhoto` row in a single database transaction. If any storage upload fails or the database commit fails, the handler immediately executes best-effort `delete` calls for any keys uploaded during that attempt (and any remaining keys are reclaimed by the periodic orphan sweeper).
2. **Photo, Cocktail, and Avatar Deletion (Transactional Outbox + Post-Commit Delete):**
   - **Single Cocktail Photo deletion (`FLW-001`, `FLW-005` `write`+):** Inside one database transaction, delete the `CocktailPhoto` row (reconciling Hero Photo state per `DOM-003` / `REV-002 [D1]`) and insert its 3 derivative keys into `media_deletion_outbox`.
   - **Cocktail deletion (`FLW-001`, `FLW-005` `admin`):** Inside the atomic cascade-delete transaction removing the `Cocktail`, its `RecipeItem`s, `CocktailPhoto`s, and `Review`s, insert all attached derivative keys into `media_deletion_outbox`.
   - **Avatar refresh or User Profile deletion (`EXT-001`, `REV-002 [D6]`):** Inside the transaction updating `avatar_hash16` or deleting a `User Profile`, insert the superseded/removed avatar key into `media_deletion_outbox`.
   - Immediately after transaction commit, run best-effort `MediaBlobStore.delete` for each outbox key (S3/R2 `DeleteObject` is idempotent) and delete the outbox row upon confirmation.
3. **Periodic Retry & Orphan Sweeper:**
   - **Outbox retry:** A lightweight scheduled sweep (invoked periodically in-process or via managed cron/CLI, zero separate queue infrastructure) retries any uncompleted `media_deletion_outbox` entries with bounded backoff until storage confirms deletion.
   - **Bucket reconciliation:** A periodic maintenance sweep (e.g., daily/weekly or on-demand CLI command) lists keys under `cocktails/` and `avatars/`, skips any object younger than a `24-hour` grace window (avoiding races with in-flight uploads), and deletes any object key not referenced by an active `CocktailPhoto` or `UserProfile` row.

## Consequences
- **Positive:**
  - Keeps media storage at **`$0/month`** on Cloudflare R2's free tier (`< 1.5 GB` at full household scale) while remaining stateless and portable across any S3-compatible provider or local volume (`NFR-004`).
  - Enforces strict `NFR-001` privacy: zero public bucket URLs, zero direct Google avatar loads on guest/TV clients (`REV-002 [G5]`), zero raw EXIF/GPS metadata stored at rest, and immediate revocation across House Code rotations, display revocations, and API Token revocations.
  - Resolves **`REV-004 [D2]`** (media delivery) cleanly: browsers, Promotion Mode displays, and `API Clients` consume the exact same authenticated media routes with immutable `ETag` short-circuiting and `Cache-Control: private` headers (`NFR-002`).
  - Eliminates queue/worker operational overhead (`NFR-004`) while guaranteeing atomic photo availability and clean orphan reclamation.
- **Negative / Trade-offs:**
  - Streaming uncached media through the web monolith consumes app-server bandwidth and CPU (acceptable for `< 50` concurrent guests with `<= 150 KB` / `<= 600 KB` WebP derivatives and private client caching, but would require a private CDN/edge worker layer if Home Bar ever grew beyond single-household scale).
  - Synchronous in-process HEIC/JPEG decoding requires `libvips` + `libheif` in the deployment container image and adds ~`0.5–1.5s` latency to photo upload requests; concurrency must stay bounded (`<= 2` concurrent transforms) on low-RAM (`512 MB`) hobby containers.
  - Discarding raw uploaded originals means future re-encoding to higher-resolution variants would start from the `2048 px` `display` WebP derivative (or re-upload), which is an acceptable trade-off at personal household scale to guarantee zero EXIF/GPS retention and minimal backup size.
  - `Cache-Control: private, max-age=900` allows an already-loaded browser tab to serve an image from its own private local cache for up to 15 minutes without re-checking the server; any catalog/API navigation is still blocked immediately on revocation, and all fresh requests fail immediately with `401`.
- **Follow-up Actions:**
  - **Cross-ADR Reconciliation:**
    - `ADR-001` (Tech Stack & Hosting): Ensure the chosen runtime/container image ships `libvips` with `libheif` support (for server-side HEIC/HEIF conversion), allocates `>= 512 MB` RAM for safe bounded-concurrency image transforms, includes an S3-compatible SDK, and incorporates `media/` directory bundling in the `NFR-004` backup procedure.
    - `ADR-002` (Auth & API Tokens): Provide shared request-auth middleware for `CMP-005` media routes (supporting Guest Pass + epoch, Co-Host session + allowlist, Promotion Display Session, and `API Token` `Authorization: Bearer`) and apply `last_used` write-throttling (`REV-004 [D3]`) on media reads so catalog thumbnail bursts do not cause DB write amplification.
    - `ADR-004` (API Conventions & Promotion Sync): Align `multipart/form-data` photo upload conventions (`REV-004 [D4]`), map upload/auth media errors (`401`, `403`, `413`, `415`, `422`) to the standard JSON error envelope—including distinct `401` revoked/expired vs. `403` scope-violation codes for Promotion Display Sessions (`REV-002 [D5]`)—and align Promotion Mode client media preloading/cache-purge behavior (`NFR-003`).
  - **Wave 2 Design Entities (`governed_by: [ADR-003]`):**
    - `CMP-005` (*Gated Media & Portable Export*) and `CTR-007` (*Gated Media & Backup Export API*) — own `MediaBlobStore`, upload validation/processing pipeline, gated media streaming endpoints, `media_deletion_outbox`, orphan sweeper, and portable media export.
    - `CMP-001` (*Access, Identity & Pairing*), `CTR-001` (*Google OIDC*), and `DOM-001` (*User Profile & Identity*) — integrate SSRF-safe avatar copy/refresh on Google sign-in and User Profile avatar cleanup (`REV-002 [D6]`).
    - `CMP-002` (*Catalog & Inventory*), `CTR-003`, `CTR-004`, and `DOM-003` (*Cocktail, Recipe & Photo Gallery*) — persist derivative dimensions/metadata, enforce Hero Photo invariants (`REV-002 [D1]`), and render lazy-loaded `thumb`/`detail` derivatives.
    - `CMP-004` (*Promotion Mode Engine & Display Client*) and `CTR-006` (*Promotion Deck, Check-In & Settings API*) — emit gated `display` Hero Photo and eligible High-Rater `avatar` routes and manage client-side preload/eviction/purge lifecycles.
