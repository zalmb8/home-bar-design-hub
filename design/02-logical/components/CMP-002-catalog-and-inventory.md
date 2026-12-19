---
id: CMP-002
type: cmp
title: "Catalog and Inventory"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  parent: [SYS-001]
  consumes: [CTR-002, CTR-005, CTR-007]
  exposes: [CTR-003, CTR-004]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CMP-002: Catalog and Inventory

## Purpose & Boundaries

Owns the vertical Catalog, Recipe, Photo Gallery metadata, Canonical Ingredient, Stocked Bottle, On-Hand Inventory, and Makeable computation slice inside the **Home Bar** monolith (`home-bar-app`), encompassing both the server-side domain/query/API layer (`CTR-003`, `CTR-004`)—including **sole external HTTP and OpenAPI 3.1 ownership** of all `/api/v1/cocktails/{cocktailId}/photos*` routes (`POST`, `PATCH`, `PUT .../order`, `DELETE`)—and the folded mobile-first browser UI surfaces (**Catalog Viewer** and **Co-Host Curation & Inventory UI**).

**Explicitly does NOT own:**

- Authentication, Google OIDC, Guest Access gate / House Code / Invite Links, Promotion Display Session pairing, or API Token lifecycle (`CMP-001` / `CTR-002`).
- Review submission, moderation, or Aggregate Rating persistence (`CMP-003` / `CTR-005`, consumed for Cocktail card/detail rating summaries and coordinated during Cocktail deletion).
- Promotion Mode display client, check-in polling, or Promotion Mode Settings (`CMP-004` / `CTR-006`, which reads eligible Makeable Cocktails and Hero Photos via `CTR-003` in-process read projections).
- Binary image validation/transcoding (`sharp`, `max 2` concurrent transforms), private Cloudflare R2 `MediaBlobStore`, gated media streaming (`/api/v1/media/*`), `media_deletion_outbox` background sweeping, or portable `.tar.gz` export generation (`CMP-005` / `CTR-007`, consumed via in-process service methods `processAndUploadCocktailPhoto`, `enqueueMediaDeletions`, and `triggerOutboxDrain` during photo upload and deletion).

## Responsibilities

### Server-Side Catalog, Search, Inventory & Makeable Engine

- Executes authoritative PostgreSQL queries via Drizzle ORM (`ADR-001`) computing live `effectiveInStock` and `isMakeable` (`DOM-004`) on read with zero stale denormalized stock flags.
- Runs `pg_trgm` / GIN multi-facet filtering and free-text / brand-name search enforcing `REV-002 [D3]` semantics (per-`RecipeItem` `matchesBottle(C, B)` predicate supporting multiple `RecipeItem`s for the same `CanonicalIngredient` while preventing cross-bottle pinned over-matching; requiring `isMakeable(C) === true` AND at least one query-matching bottle `B` with `matchesBottle(C, B)` and `B.inStock === true` when `makeableOnly=true`, and surfacing stock/missing-item state plus `matchedBottles[]` across both `makeableOnly=true` and `makeableOnly=false`).
- Serves as the **sole HTTP and OpenAPI 3.1 owner** of all Cocktail Photo gallery routes (`/api/v1/cocktails/{cocktailId}/photos*` in `CTR-004`), enforcing `DOM-003`'s `20`-photo gallery cap (`422 VALIDATION_ERROR`), forced `isHero = true` on `NoPhotos` regardless of caller input, atomic `displayOrder` collision shifting on `POST` inside deferred-constraint transactions, and delegating binary validation/transcoding/R2 upload/outbox cleanup to `CMP-005`'s in-process `CTR-007` service methods (`processAndUploadCocktailPhoto`, `enqueueMediaDeletions`, `triggerOutboxDrain`) while propagating `503 SERVICE_UNAVAILABLE` with `Retry-After: 5` when `CMP-005`'s `max 2` `sharp` transform semaphore saturates.
- Enforces ACID transactions with `SELECT ... FOR UPDATE` row locking on Cocktail gallery mutations (`DOM-003` Hero Photo auto-promotion per `REV-002 [D1]`), Stocked Bottle last-bottle deletion reverting parent Canonical Ingredient to `DirectOutOfStock` (`DOM-004`), pinned-bottle-to-ingredient integrity (`conceptual-domain.md` Rule 2), and `REV-004 [D6]` Cocktail deletion confirmation checks (`409 CONFIRMATION_REQUIRED` evaluated against `CTR-005` `getCocktailTotalReviewCount(tx, cocktailId)` for `?confirmDeleteReviews=true` and optional `?expectedReviewCount=<n>`).
- Exposes Zod-validated `/api/v1/` JSON Route Handlers (`CTR-003`, `CTR-004`) integrated with `ADR-004` OpenAPI 3.1 generation, `Idempotency-Key` support on `POST` mutations, `X-RateLimit-*` headers on `2xx` programmatic API responses, centralized auth/scope/rate-limit middleware (`CTR-002`), and typed in-process read/export projections (`CTR-003`) for `CMP-001`, `CMP-003`, `CMP-004`, and `CMP-005`.

### Folded UI Surface 1: Mobile-First Catalog Viewer (`FLW-002`, `NFR-002`)

- Server-rendered via Next.js App Router React Server Components (RSC) with Tailwind CSS for **`360px`+ mobile viewports with zero horizontal scrolling** and **`< 2.0s` 4G mobile LCP** (`NFR-002`, `ADR-001`).
- Renders gated `thumb` (`<= 150 KB`) and `detail` (`<= 300 KB`) WebP derivatives (`/api/v1/media/cocktails/{photoId}/{variant}` per `ADR-003`) using persisted `width`/`height` dimensions (`DOM-003`) for explicit aspect ratios (zero layout shift), eager-loading above-the-fold LCP card images and `loading="lazy"` on below-the-fold cards and gallery slides.
- Renders a clean, stylized placeholder illustration for 0-photo Cocktails (`NoPhotos` state, `conceptual-domain.md` Rule 6).
- Defaults to the **Makeable** view (`makeableOnly=true`) with a one-tap toggle to **"Show All Cocktails"** (`makeableOnly=false`) that clearly highlights missing required Canonical Ingredients or pinned Stocked Bottles on un-Makeable cards and detail views; displays a friendly empty state with a one-tap "Show All Cocktails" button when `0` Cocktails are Makeable (`FLW-002`).
- Provides instant mobile-friendly search (`q` / brand name) and multi-value filter chips (`baseSpirit`, `flavorProfile`, `tag`), plus Cocktail detail views listing normalized Recipe Items, currently available `In Stock` Stocked Bottles and short preference/allergen notes (`glossary.md`), original household preparation steps/notes, optional attribution, photo gallery, and **Aggregate Rating** (`"4.6 ★ (8)"` or `"Be the first to rate!"`).
- Handles Promotion Mode slide QR deep-links cleanly (`FLW-002`): if a deep-linked Cocktail just became un-Makeable, opens its detail view with missing required items highlighted and a quick return link to Makeable Cocktails; if the Cocktail was deleted, displays a brief non-blocking notice on the Makeable Catalog Viewer.

### Folded UI Surface 2: Co-Host Curation & Inventory UI (`FLW-001`, `NFR-002`)

- Mobile-first (`360px`+) Co-Host workspace accessible only to allowlisted Household Co-Hosts (`CTR-002`), featuring quick one-tap `In Stock` / `Out of Stock` toggles on Canonical Ingredients (when `bottleCount == 0`) and Stocked Bottles with clear badges distinguishing `Direct` vs. `Bottle-Derived` stock (`DOM-004`) and immediate feedback on affected Makeable Cocktail counts.
- Structured Cocktail & Recipe Item editor that constrains the optional pinned **Stocked Bottle** picker strictly to Stocked Bottles belonging to the selected **Canonical Ingredient** (`FLW-001`, `conceptual-domain.md` Rule 2) and validates required fields before submission.
- Photo gallery manager supporting `multipart/form-data` uploads (`<= 10 MB`, sole HTTP owner `CTR-004` delegating binary processing to `CTR-007`) with inline validation errors (and retryable `503` backpressure notice) that preserve unsaved Cocktail form fields, accessible drag/button gallery reordering via `PUT /api/v1/cocktails/{cocktailId}/photos/order`, one-tap Hero Photo designation and `altText` editing via `PATCH`, and photo deletion reflecting automatic Hero Photo promotion (`REV-002 [D1]`).
- Destructive Cocktail deletion confirmation dialog that fetches the authoritative total (`visible + hidden`) Review count (via `CTR-005` `getCocktailTotalReviewCount`, the Co-Host-only `totalReviewCount` field on `GET /api/v1/cocktails/{cocktailId}`, or a dry-run `409`), displays the exact number of Reviews (and photos) that will be permanently removed, and submits `DELETE /api/v1/cocktails/{cocktailId}?confirmDeleteReviews=true&expectedReviewCount=<n>` (or `?expectedReviewCount=0` when deleting a `0`-review Cocktail) so mid-dialog Reviews are deterministically caught (`FLW-001`, `REV-004 [D6]`).
- **Mid-edit session-expiry draft preservation (`FLW-001`, `NFR-001`):** Automatically snapshots unsaved Cocktail, Recipe Item, Canonical Ingredient, and Stocked Bottle form fields into browser **`sessionStorage`** (keyed by route/entity ID, excluding credentials and binary files). If a Co-Host's session expires mid-edit (`401 COHOST_SESSION_EXPIRED`), the UI prompts Google re-authentication and restores the unsaved draft cleanly upon return, clearing the snapshot on successful save, explicit discard, explicit logout (`POST /api/v1/auth/logout`), or `403 FORBIDDEN_COHOST_REQUIRED` (e.g., if the account was removed from `COHOST_ALLOWLIST`).

## Tech Stack & Runtime

- **Language / Framework:** TypeScript (`strict`), Node.js 22 LTS, Next.js App Router (React 19 Server Components + selective Client Components + `/api/v1/*` Route Handlers), Tailwind CSS, Zod validation + OpenAPI 3.1 schema generation (`ADR-001`, `ADR-004`).
- **Data Store:** Railway Managed PostgreSQL 16+ accessed via Drizzle ORM (`pg_trgm` and GIN indexes for catalog/brand search; partial unique index on `cocktail_photos (cocktail_id) WHERE is_hero = true`; composite FK `(pinned_bottle_id, ingredient_id)` on `recipe_items`; `ADR-001`).
- **Deployment Unit:** Vertical module inside the `home-bar-app` containerized Next.js monolith deployed on Railway Hobby (`repos: [home-bar-app]`, `ADR-001`).

## Interfaces

- **Exposes:**
  - `CTR-003` (*Catalog Viewer and Search API*) — Authenticated read/search/filter JSON endpoints for Guests, Co-Hosts, and API Clients (`read`+), plus typed in-process read and export projections consumed by `CMP-001` (`cocktailExists`), `CMP-003` (`getCocktailSummary`), `CMP-004` (`listMakeableCocktailsWithHeroAndKeyIngredients`), and `CMP-005` (`getMediaEligibility`, `getCatalogExportProjection`).
  - `CTR-004` (*Co-Host and API Client Catalog and Inventory API*) — Authenticated curation, sole HTTP/OpenAPI Cocktail Photo gallery (`POST`/`PATCH`/`PUT .../order`/`DELETE`), inventory toggle, and guarded deletion JSON/multipart endpoints for Co-Hosts and API Clients (`write`+ / `admin`).
- **Consumes:**
  - `CTR-002` (*Guest Access, Auth, Pairing, and API Token API* — `CMP-001`) — Server-side auth middleware, Guest Pass `Access Epoch` checks, per-request Co-Host allowlist verification, API Token scope evaluation, CSRF Origin validation, and rate-limit enforcement.
  - `CTR-005` (*Reviews and Moderation API* — `CMP-003`) — In-process read projection for `Aggregate Rating` (`averageRating`, `reviewCount`) on catalog cards/details, and authoritative total (`visible + hidden`) Review count (`getCocktailTotalReviewCount(tx, cocktailId)`) + transactional cascade cleanup on Cocktail deletion (`REV-004 [D6]`).
  - `CTR-007` (*Gated Media and Backup Export API* — `CMP-005`) — In-process service methods `processAndUploadCocktailPhoto` (synchronous `sharp` validation/derivative pipeline with `max 2` transform semaphore and private R2 upload), `enqueueMediaDeletions` (transactional `media_deletion_outbox` enqueueing on photo/Cocktail deletion), and `triggerOutboxDrain` (post-commit best-effort R2 deletion trigger), plus gated media delivery paths (`/api/v1/media/cocktails/{photoId}/{variant}`) (`ADR-003`).

## Owned Data & State

- **`DOM-003` (*Cocktail, Recipe, and Photo Gallery*):** Owns `cocktails`, `recipe_items`, and `cocktail_photos` tables, Hero Photo invariants (`REV-002 [D1]`), and derivative dimension metadata (`ADR-003`).
- **`DOM-004` (*Canonical Ingredient, Stocked Bottle, and Makeable State*):** Owns `canonical_ingredients` and `stocked_bottles` tables, direct vs. bottle-derived stock state transitions, last-bottle conservative revert, and the authoritative on-read Makeable derivation function.

## Failure Modes & Resilience

| Dependency / Failure | Expected Behavior | Fallback / Retry Policy |
| :--- | :--- | :--- |
| PostgreSQL transient disconnect, pool exhaustion, or query timeout (`ADR-001`) | API routes return `503 SERVICE_UNAVAILABLE` (`retryable: true`) with zero partial writes (ACID transaction rollback); RSC pages render a clean non-leaking error boundary with a manual Retry action. | Drizzle/node-postgres uses bounded connection pool and statement timeouts; read-only queries and idempotent `PUT`/`PATCH` (or `Idempotency-Key` `POST`) requests may be retried by clients with bounded backoff (`ADR-004`). |
| `CTR-007` / Cloudflare R2 failure or `sharp` transform semaphore saturation (`max 2`) during Cocktail Photo upload (`ADR-003`) | `POST .../photos` commits zero `CocktailPhoto` rows (rolling back any uploaded R2 keys best-effort) and returns `503 SERVICE_UNAVAILABLE` (`retryable: true`); when `CMP-005`'s `max 2` `sharp` semaphore saturates, includes `Retry-After: 5`. | Co-Host UI preserves all unsaved Cocktail form fields (and `sessionStorage` draft) and surfaces a non-destructive retry action (`FLW-001`); clients honor `Retry-After`; any leftover R2 blobs are reclaimed by `CMP-005`'s orphan sweeper. |
| Photo upload fails size (`> 10 MB`), MIME, or pixel/corruption validation (`NFR-002`, `ADR-003`) | Rejects immediately with `413 PAYLOAD_TOO_LARGE`, `415 UNSUPPORTED_MEDIA_TYPE`, or `422 VALIDATION_ERROR` (`retryable: false`) without modifying existing gallery photos. | Co-Host UI displays an inline actionable validation message while keeping all unsaved Cocktail form fields intact (`FLW-001`). |
| `CTR-007` / Cloudflare R2 transient failure during post-commit photo or Cocktail delete | PostgreSQL transaction commits cleanly with derivative keys durably recorded via `enqueueMediaDeletions` in `media_deletion_outbox` (`ADR-003`); post-commit `triggerOutboxDrain` is best-effort and the API still succeeds (`200 OK`) with zero dangling DB photo pointers. | `CMP-005`'s periodic outbox sweeper retries idempotent S3 `DeleteObject` calls with bounded backoff until confirmed deleted (`ADR-003`). |
| Co-Host session expires (`401 COHOST_SESSION_EXPIRED`) or Co-Host is removed from allowlist (`403 FORBIDDEN_COHOST_REQUIRED`) mid-edit | Server rejects mutation immediately (`NFR-001`); zero partial writes occur. | On `401 COHOST_SESSION_EXPIRED`, Co-Host UI retains unsaved form state in browser `sessionStorage`, prompts Google sign-in (`CTR-002`), and restores the draft cleanly after re-authentication (`FLW-001`). On explicit logout (`POST /api/v1/auth/logout`) or `403 FORBIDDEN_COHOST_REQUIRED`, the UI immediately clears all `sessionStorage` drafts. |
| Bar Guest's 24h Guest Pass expires or House Code rotates mid-browse (`401 GUEST_PASS_*`) | Server blocks all catalog HTML and `CTR-003` API reads immediately with zero Cocktail data leaked (`NFR-001`). | Browser routes redirect cleanly to the minimal House Code entry screen (`FLW-002`); underlying Google `hb_identity` stays intact for frictionless recovery upon re-scanning a QR code. |
| `CTR-005` (Reviews) PostgreSQL failure on catalog read or delete confirmation check | **Fail closed** with `503 SERVICE_UNAVAILABLE` (`retryable: true`) on both `CTR-003` catalog reads (same in-process PostgreSQL database per `ADR-001`, keeping `aggregateRating` strictly non-null `{ averageRating: number \| null, reviewCount: integer }` with zero schema-violating `aggregateRating: null` payloads) and `DELETE /api/v1/cocktails/{cocktailId}` (so the `REV-004 [D6]` `reviewCount` guard is never bypassed). | Automated retry only on `503` (`retryable: true`) with bounded backoff. |
| Concurrent photo deletion/reorder or concurrent Review submitted during Cocktail delete confirmation | Row-level `SELECT ... FOR UPDATE` on `cocktails` serializes gallery writes so Hero Photo auto-promotion (`REV-002 [D1]`), deferred `displayOrder` collision shifting, and the partial unique index never race. On `DELETE /api/v1/cocktails/{cocktailId}`, supplying `?expectedReviewCount=<n>` (always sent by the Co-Host UI) causes the server to compare against `CTR-005` `getCocktailTotalReviewCount(tx, cocktailId)` inside the locked transaction and return `409 CONFIRMATION_REQUIRED` with the updated `details.reviewCount` whenever a Review arrives mid-confirmation. | Co-Host UI refreshes the confirmation dialog with the updated `details.reviewCount` and re-prompts; API Clients either supply `expectedReviewCount` for optimistic race detection or pass `?confirmDeleteReviews=true` without `expectedReviewCount` to explicitly confirm deletion of all current Reviews (`REV-004 [D6]`). |
| Rate-limit quota exceeded (`429 RATE_LIMITED`) on API mutations or photo uploads (`ADR-004`) | Rejects excess burst cleanly with `Retry-After` and `X-RateLimit-*` headers without overloading single-container CPU/RAM (`NFR-004`). | Clients honor `Retry-After` before retrying; UI shows a brief non-blocking rate-limit notice without discarding form state. |
| Deep-linked Cocktail from Promotion Mode QR was deleted or became un-Makeable (`FLW-002`) | Un-Makeable Cocktail still loads via `CTR-003` with missing required items highlighted; deleted Cocktail (`404 NOT_FOUND`) triggers redirect to Makeable Catalog Viewer with a brief non-blocking notice. | Zero dead-end error pages for Bar Guests; Guest Pass remains established (`FLW-002`). |
