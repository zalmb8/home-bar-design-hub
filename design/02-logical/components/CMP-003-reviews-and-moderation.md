---
id: CMP-003
type: cmp
title: "Reviews and Moderation"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
repos: [home-bar-app]
links:
  parent: [SYS-001]
  consumes: [CTR-002, CTR-003, CTR-007]
  exposes: [CTR-005]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CMP-003: Reviews and Moderation

## Purpose & Boundaries

`CMP-003` owns the complete vertical slice—PostgreSQL persistence (`DOM-005`), transactional domain services, `/api/v1/` HTTP Route Handlers (`CTR-005`), in-process read projections, and folded Next.js mobile-first UI surfaces—for **Bar Guest** (`ACT-002`) and **Household Co-Host** (`ACT-001`) **Reviews**, live **Aggregate Rating** calculation, **High-Rater Comment** projection for **Promotion Mode**, and **Moderated Review** workflows (soft-hide with retained per-`(author, Cocktail)` tombstone, un-hide, hard-delete, and per-guest removal requests) across both browser and `admin`-scoped **API Client** (`ACT-003`) callers.

`CMP-003` explicitly does **not** own Google OIDC authentication, session/cookie issuance, Co-Host allowlist evaluation, or `UserProfile` storage (`CMP-001` / `DOM-001`); Cocktail, recipe, ingredient, or **Makeable** state curation (`CMP-002` / `DOM-003`, `DOM-004`); Promotion Mode slide rotation, display check-in polling, or TV caching (`CMP-004` / `DOM-006`); object storage, avatar fetching/resizing, or backup archive assembly (`CMP-005` / `CTR-007`); or reviewer blocking/banning (out of scope per `SYS-001`).

## Responsibilities

### Server-Side Domain Logic & Projections

- **Single-Review Upsert & Retained-Hide Enforcement:** Enforces at most one active `Review` per `(cocktail_id, author_user_id)` on any Cocktail (Makeable or un-Makeable) inside an ACID PostgreSQL transaction. Checks `review_hides` (`DOM-005`) on every author upsert and preserves `review_hides` across author self-deletes (`DELETE .../reviews/me`), guaranteeing `0` self-unhide bypasses (`NFR-001`, `REV-002 [B1]`).
- **Input Validation & XSS-Safe Plain-Text Handling:** Validates all payloads with shared **Zod** schemas (`1.0–5.0` stars in `0.5`-star steps; optional comment `<= 1000` Unicode code points; optional internal moderation reason `<= 250` chars). Normalizes comments to trimmed NFC plain text with control characters stripped (preserving `\n`) and enforces React/HTML output escaping on all UI renders (`FLW-002`).
- **Live Aggregate Rating Computation:** Computes `{ averageRating, reviewCount }` directly from `visibility = 'visible'` Reviews (Co-Host and Bar Guest Reviews weighted identically, zero minimum count, arithmetic mean rounded half-up to 1 decimal place, `null` / `0` when none exist), preventing denormalized drift across edits, self-deletes, and moderation changes.
- **High-Rater Comment Projection (`NFR-003`):** Projects eligible `visible` Reviews with `rating >= 4.0` and non-empty trimmed comments (ordered deterministically by `rating_half_stars DESC, updated_at DESC, id ASC`) with reviewer `displayName` and Home Bar-held gated avatar URL (`/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`, never email) for `CMP-004`'s 30-second Promotion Deck polling and strong `ETag` computation (`<= 60s` freshness guarantee).
- **Moderation & Transactional Lifecycle Coordination:**
  - Executes atomic soft-hide (`review_hides` upsert + `visibility = 'hidden'`), un-hide (`review_hides` delete + `visibility = 'visible'`), and hard-delete (`reviews` delete + `review_hides` delete) strictly for `COHOST_BROWSER` and `admin` `API Tokens`.
  - Executes confirmed per-guest bulk hard-delete (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`), removing all `reviews` and `review_hides` for that `author_user_id` and invoking `CMP-001`'s `DOM-001` User Profile cleanup callback (`REV-002 [D6]`) in the same transaction so the guest's profile and avatar copy are cleaned up and excluded from future exports when unreferenced.
  - Supports `CMP-002`'s Cocktail hard-delete flow via `getCocktailTotalReviewCount(cocktailId)` (for the `FLW-001` warning confirmation) and PostgreSQL `ON DELETE CASCADE` on `reviews` and `review_hides`.
- **Portable Backup Projection (`NFR-004`, `ADR-001`):** Supplies `CMP-005`'s export builder with the allowlisted structured projection of both `reviews` and `review_hides` (including `authorUserId`, `displayName`, and relative avatar path, excluding guest emails and internal `api_token_id` values) so retained soft-hides survive backup and restore.

### Folded UI Surfaces (Mobile-First Next.js App Router, `360px`+ per `NFR-002`)

- **Guest & Co-Host Review Section and Form (embedded on Cocktail Detail Pages, `FLW-002`):**
  - Renders the Aggregate Rating badge (`4.3 ★ (12)` or `"Be the first to rate!"`) and paginated `visible` Reviews showing reviewer `displayName`, gated Home Bar avatar copy (falling back cleanly to an accessible initials badge when `avatarUrl` is `null` or fails to load), star rating, escaped plain-text comment, and timestamp.
  - For an anonymous `GUEST_PASS` holder without `hb_identity`, renders a touch-friendly `"Sign in with Google to rate & review"` button triggering `CMP-001`'s OIDC sign-in (`CTR-002`) with validated same-origin `return_to` back to the Cocktail detail page.
  - For a Google-authenticated Bar Guest (with active `GUEST_PASS`) or Household Co-Host, renders a `360px`-safe half-star selector (`1.0–5.0` in `0.5` steps), bounded optional comment textarea with live character count (`0 / 1000`), and a **visible Promotion Mode featuring notice** (`FLW-002`, `REV-002 [S3]`) explicitly informing the reviewer that comments rated `4.0` stars or higher may be displayed with their Google display name and avatar on the bar's room-visible Promotion Mode screen (and that a Co-Host may hide any Review).
  - Prefills the caller's existing Review (`viewerReview`) for in-place editing (`PUT .../reviews/me`) and offers a confirmed self-delete action (`DELETE .../reviews/me`), working identically on Makeable and un-Makeable Cocktails.
- **Co-Host Moderation Queue & Inline Controls (`FLW-004`):**
  - Rendered strictly for allowlisted `Household Co-Hosts` (never visible to Bar Guests or Promotion Displays).
  - Lists both `visible` and `hidden` Reviews with filters for `cocktailId`, `visibility` (`all`, `visible`, `hidden`), and `authorId`, displaying Cocktail name, reviewer `displayName` + gated avatar (or initials badge), rating, plain-text comment, visibility pill, and `hiddenAt` / internal `reason` metadata.
  - Provides explicit **Soft-Hide** (with optional internal reason input), **Un-Hide**, and confirmed **Hard-Delete** controls with clear copy distinguishing retained-hide suppression from permanent deletion + hide clearance, plus a confirmed **Remove All Reviews by Guest** workflow (`REV-002 [D6]`).

## Tech Stack & Runtime

- **Language / Framework:** TypeScript (`strict`), Next.js App Router (React 19 Server Components + selectively hydrated client islands for the half-star Review Form and Moderation Queue, `/api/v1/` Route Handlers), Tailwind CSS (mobile-first utility styling with zero horizontal scroll at `360px`), and **Zod** for request/response validation and OpenAPI 3.1 schema generation (`ADR-001`, `ADR-004`).
- **Data Store:** Railway Managed PostgreSQL 16+ accessed via **Drizzle ORM** (`reviews` and `review_hides` tables, ACID transactions, `UNIQUE` / `CHECK` / `ON DELETE CASCADE` constraints, and indexed SQL aggregations per `ADR-001`).
- **Deployment Unit:** Home Bar containerized full-stack monolith (`home-bar-app`, Node.js 22 LTS on Railway Hobby, single origin per `ADR-001`).

## Interfaces

- **Exposes:**
  - `CTR-005` (*Reviews and Moderation API*) — HTTP `/api/v1/` endpoints for reading visible Reviews, author upsert/self-delete (`/reviews/me`), Co-Host/`admin` moderation queue, soft-hide, un-hide, hard-delete, and bulk guest Review removal, plus in-process read projections (`getAggregateRatings`, `listVisibleReviews`, `getEligibleHighRaterComments`, `getCocktailTotalReviewCount`) consumed by `CMP-002` and `CMP-004`.
- **Consumes:**
  - `CTR-002` (`CMP-001` — *Guest Access, Auth, Pairing, and API Token API*): Centralized default-deny server-side auth/scope middleware (`hb_guest_pass` + `Access Epoch`, `hb_identity` + per-request `COHOST_ALLOWLIST`, `hb_display` auth-before-scope isolation, `Authorization: Bearer` `API Token` scope & hard-ban enforcement); Google OIDC sign-in redirect URL for the Review Form; `UserProfile` read projection (`displayName`, `avatarHash16`); and the transactional `DOM-001` User Profile cleanup callback invoked on bulk guest Review removal (`REV-002 [D6]`).
  - `CTR-003` (`CMP-002` — *Catalog Viewer and Search API*): Verifies target `cocktailId` existence before Review reads/upserts and resolves Cocktail names for the Co-Host Moderation Queue; coordinates with `CMP-002` on Cocktail deletion cascades.
  - `CTR-007` (`CMP-005` — *Gated Media and Backup Export API*): References gated Home Bar-held reviewer avatar paths (`/api/v1/media/avatars/{userId}/{avatarHash16}`, `Cache-Control: private` per `ADR-003`) in Review cards and Moderation Queue UI, and integrates `DOM-005`'s `reviews` + `review_hides` allowlisted projection into `NFR-004` portable exports.

## Owned Data & State

- Exclusively owns **`DOM-005`** (*Review and Retained Moderation State*), persisted in PostgreSQL tables `reviews` and `review_hides`.
- Holds no long-lived in-process mutable domain state (all Review reads, Aggregate Ratings, and High-Rater Comment projections read authoritative PostgreSQL state so moderation updates and author edits are reflected immediately on Catalog pages and within `<= 60s` on Promotion Mode check-ins per `NFR-003`).

## Failure Modes & Resilience

| Dependency / Failure | Expected Behavior | Fallback / Retry Policy |
| :--- | :--- | :--- |
| `EXT-001` (Google OIDC) unavailable or Bar Guest cancels sign-in (`CTR-002`) | Reading `visible` Reviews and Aggregate Ratings remains `100%` unaffected for active Guest Passes, Co-Hosts, and `API Clients`. Users who already hold a valid `hb_identity` can still submit/edit Reviews. New Google sign-ins fail or cancel cleanly without corrupting the active Guest Pass. | Return guest to the Cocktail detail page in read-only Guest Pass mode with a non-blocking retry button (`FLW-002`); return `503 SERVICE_UNAVAILABLE` (`retryable: true`) only if the OIDC exchange itself fails. |
| Reviewer avatar missing (`avatarUrl: null`) or gated avatar fetch (`CTR-007`) returns `404` / transient `5xx` | Review list, Review Form, Moderation Queue, and Promotion Deck High-Rater Comment assembly never fail or block rendering. | Client UI and Promotion Mode render a deterministic, accessible initials fallback badge derived from `displayName` (`ADR-003`, `FLW-003`); zero external Google URL fallback. |
| Untrusted input: XSS/HTML payload, invalid star step (`e.g., 3.3` or `0.5`), or comment `> 1000` chars | Rejected server-side by Zod before touching PostgreSQL; stored comments are plain text only and output-escaped on render (`0` XSS). | Return `422 VALIDATION_ERROR` (`retryable: false`) with field-level `details.fields`; UI highlights invalid fields inline without clearing valid inputs. |
| Guest Pass expires (`24h`) or House Code is rotated mid-session before Review submit (`CTR-002`) | Server immediately rejects the read or mutation with `401 GUEST_PASS_EXPIRED` or `401 GUEST_PASS_REVOKED` (`0` writes persisted). Underlying `hb_identity` session remains intact (`NFR-001`). | Browser redirects to the House Code entry screen (API returns `401`, `retryable: false`); once the guest re-scans a Promotion Mode QR or enters the House Code, Review capability resumes without repeating Google sign-in (`FLW-002`). |
| `API Token` (including `admin`) attempts Review authorship, or `read`/`write` `API Token` calls moderation routes | Rejected immediately by centralized `CMP-001` middleware before domain execution (`0` state mutation). | Return `403 API_TOKEN_ACTION_FORBIDDEN` or `403 API_TOKEN_INSUFFICIENT_SCOPE` (`retryable: false`); do not retry. |
| Active `Promotion Display Session` erroneously calls a `CTR-005` endpoint | `CMP-001` middleware validates display session authenticity/revocation/expiry first (`401 DISPLAY_SESSION_*`), then rejects active displays with `403 FORBIDDEN_SCOPE`. | Display client logs a diagnostic warning and keeps rotating slides without wiping its cache (`REV-002 [D5]`, `ADR-004`). |
| Concurrent duplicate `PUT .../reviews/me` or simultaneous author edit/self-delete vs. Co-Host `hide` | Handled inside a single PostgreSQL transaction locking the `(cocktail_id, author_user_id)` key and using `INSERT ... ON CONFLICT DO UPDATE` alongside `review_hides` check. | Guarantees `<= 1` Review per user per Cocktail and `0` self-unhide races; any serialization conflict retries once transparently server-side or returns `503 SERVICE_UNAVAILABLE` (`retryable: true`). |
| Target Cocktail hard-deleted by Co-Host/`admin` (`CMP-002`) concurrently with Review submit | Transaction detects missing `cocktail_id` (`FK` / pre-check) and rolls back cleanly with zero orphaned Review rows. | Return `404 NOT_FOUND` (`retryable: false`); Cocktail detail UI shows a non-blocking notice that the Cocktail is no longer available with a link back to the Makeable Catalog Viewer (`FLW-002`). |
| Transient PostgreSQL connection/transaction failure during write, moderation, or bulk guest removal | Entire ACID transaction rolls back, leaving **zero** partial moderation states (never `visibility = 'hidden'` without `review_hides` or partial guest Review deletion). | Return `503 SERVICE_UNAVAILABLE` (`retryable: true`) with `X-Request-Id`; callers safely retry idempotent `PUT .../reviews/me`, `POST .../hide`, and `POST .../unhide` requests (or re-run confirmed bulk delete). |
