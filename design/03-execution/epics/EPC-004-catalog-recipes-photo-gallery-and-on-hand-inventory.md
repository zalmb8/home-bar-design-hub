---
id: EPC-004
type: epc
title: "Catalog, Recipes, Photo Gallery, and On-Hand Inventory"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  implements: [CMP-002, CTR-003, CTR-004, DOM-003, DOM-004]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# EPC-004: Catalog, Recipes, Photo Gallery, and On-Hand Inventory

## Goal

Deliver the complete, production-ready Catalog, Recipe, Photo Gallery metadata, Canonical Ingredient, Stocked Bottle, On-Hand Inventory, and live Makeable subsystem (`CMP-002` / `CTR-003` / `CTR-004` / `DOM-003` / `DOM-004`) inside `home-bar-app`—spanning PostgreSQL 16 Drizzle schemas and `pg_trgm` indexes, authoritative on-read Makeable and `REV-002 [D3]` brand-name search semantics, typed in-process `CTR-003` projections, authenticated read/mutation/sole-HTTP-owner photo gallery Route Handlers, and folded `360px`+ mobile-first Catalog Viewer and Co-Host Curation/Inventory React UIs (`REV-009 [D1]`, `[D4]`).

## Scope

**In Scope:**

- PostgreSQL 16 Drizzle ORM schema and versioned SQL migration for all five `DOM-003` & `DOM-004` tables (`canonical_ingredients`, `stocked_bottles`, `cocktails`, `recipe_items`, `cocktail_photos`), composite FK `(pinned_bottle_id, ingredient_id)` enforcing bottle-to-ingredient match, partial unique Hero Photo index `UNIQUE (cocktail_id) WHERE is_hero = true`, `DEFERRABLE INITIALLY DEFERRED` `UNIQUE (cocktail_id, display_order)` constraint, case-insensitive unique name/brand indexes, and `pg_trgm` / array GIN indexes (`STR-018`).
- Authoritative live on-read `effectiveInStock`, `itemSatisfied`, `isMakeable`, and `missingRequiredItems` computation, deterministic `REV-002 [D3]` per-`RecipeItem` `matchesBottle(C, B)` brand-name search semantics (with existential `In Stock` bottle filtering under `makeableOnly=true` and `matchedBottles[]` projection), and all five `CTR-003` in-process TypeScript service projections consumed by `CMP-001`, `CMP-003`, `CMP-004`, and `CMP-005` (`STR-019`).
- Authenticated `CTR-003` read-only HTTP endpoints (`GET /api/v1/cocktails`, `GET /api/v1/cocktails/{cocktailId}`, `GET /api/v1/ingredients`, `GET /api/v1/ingredients/{ingredientId}`, `GET /api/v1/bottles`) with filter normalization, strict `1..100` pagination, fail-closed `503` non-null `aggregateRating` hydration via `CTR-005`, Co-Host/`admin`-only `totalReviewCount`, and OpenAPI 3.1 registration (`STR-020`).
- Authenticated `CTR-004` Cocktail, Canonical Ingredient, and Stocked Bottle mutation routes enforcing `write`+ vs. `admin`-only Cocktail deletion, locked `FOR UPDATE` `expectedReviewCount` + `confirmDeleteReviews=true` mid-dialog Review race protection (`REV-004 [D6]`), transactional `enqueueMediaDeletions` + post-commit `triggerOutboxDrain` on Cocktail cascade delete, `422` direct stock toggle rejection when `bottleCount > 0`, conservative last-bottle delete revert to `DirectOutOfStock`, and `409 REFERENCE_CONFLICT` guards (`STR-021`).
- Sole HTTP and OpenAPI 3.1 ownership of all `/api/v1/cocktails/{cocktailId}/photos*` routes (`POST`, `PATCH`, `PUT .../order`, `DELETE`): pre-checking Cocktail existence and `< 20` cap, invoking `CMP-005` `processAndUploadCocktailPhoto` strictly outside PostgreSQL transactions (with `503` + `Retry-After: 5` semaphore backpressure propagation and best-effort R2 key rollback on DB commit failure), `cocktails FOR UPDATE` deferred-constraint `+1` `displayOrder` collision shifting, auto-Hero on `NoPhotos`, `PATCH` restricted to `{ isHero?, altText? }`, and atomic `REV-002 [D1]` Hero Photo auto-promotion on delete (`STR-022`).
- Folded mobile-first (`360px`+ zero horizontal scroll, `< 2.0s` 4G mobile LCP via Next.js RSC) Catalog Viewer (`/`) and Cocktail Detail (`/cocktails/[cocktailId]`) UIs defaulting to Makeable with `"Show All Cocktails"` toggle, search/brand/spirit/flavor/tag filters, clean 0-photo placeholder, `matchedBottles[]` and `availableBottles` notes, Promotion QR deep-link handling, and embedded `CMP-003` Review section (`STR-023`).
- Folded mobile-first (`360px`+) Co-Host Cocktail Curation & Photo Gallery (`/admin/cocktails`) and On-Hand Inventory (`/admin/inventory`) management UIs featuring constrained pinned-bottle pickers, `10 MB` client-guarded photo uploads with `503` retryable notices, accessible gallery reorder and Hero toggle, `expectedReviewCount` confirmed deletion dialog, `sessionStorage` mid-edit session-expiry draft preservation/cleanup, and fast 1-tap `In Stock` / `Out of Stock` inventory toggles (`STR-024`).
- Deterministic Vitest (unit + PostgreSQL 16 / `LocalFs` integration) and Playwright (`360px` layout + throttled 4G LCP) verification harness proving every `REV-009 [D4]` Catalog & Inventory invariant (`VER-004`).

**Out of Scope:**

- Repository scaffolding, `Dockerfile` (`libheif`), Drizzle PG pool, shared HTTP error/pagination/headers/OpenAPI registry, and `MediaBlobStore` / `media_deletion_outbox` schema (owned by `EPC-001` / `STR-001`–`STR-005`).
- Authentication middleware (`authenticateRequest`), Google OIDC, Guest Access gate, Display Pairing, and API Token lifecycle (owned by `EPC-002` / `STR-006`–`STR-012`).
- Binary image validation/transcoding (`sharp` semaphore), private R2 upload/outbox draining, gated `/api/v1/media/*` streaming, and `.tar.gz` portable backup export (owned by `EPC-003` / `STR-013`–`STR-017`).
- Review persistence, `CTR-005` projections/routes, Review submission form internals, and Moderation dashboard (owned by `EPC-005` / `STR-025`–`STR-029`).
- Promotion Mode settings/overrides persistence, Promotion Deck assembly, and TV/tablet Display Client (owned by `EPC-006` / `STR-030`–`STR-034`).

## Execution Order & Dependencies

**Upstream Epic Dependencies (Must Land Before Full Integration):**

- `EPC-001` (`STR-002`, `STR-003`, `STR-004`): `src/db/index.ts` (`DbClient`/`DbTransaction`/`DbExecutor`), `src/db/schema/index.ts`, `src/lib/http/{errors,pagination,headers}.ts`, `src/lib/openapi/registry.ts`, `src/app/layout.tsx`.
- `EPC-002` (`STR-009`): `src/modules/access/auth-middleware.ts` (`authenticateRequest`, `RoutePolicy`), `src/modules/access/idempotency.ts`.
- `EPC-003` (`STR-013`, `STR-015`, `STR-016`): `src/modules/media/photo-pipeline.ts` (`processAndUploadCocktailPhoto`, `rollbackUploadedPhotoKeys`, `buildCocktailPhotoKeys`), `src/modules/media/outbox.ts` (`enqueueMediaDeletions`, `triggerOutboxDrain`), and gated `/api/v1/media/cocktails/[photoId]/[variant]` streaming.
- Cross-component read/count projections consumed from `EPC-005` (`CTR-005` `src/modules/reviews/projections.ts`): `getAggregateRatings(cocktailIds)`, `getCocktailTotalReviewCount(txOrDb, cocktailId)`, and `listVisibleReviews(cocktailId, opts)`. Catalog services accept injectable `CTR-005` / `CTR-007` adapters so `VER-004` runs deterministically in isolation or full integration.

**Child Story & Verification Sequence:**

1. **`STR-018`** — Define Catalog and Inventory Drizzle schema (`home-bar-app:src/db/schema/catalog.ts`), composite FKs, partial Hero index, deferred `display_order` constraint, `pg_trgm`/GIN indexes, SQL migration, and barrel export in `src/db/schema/index.ts`. *(Depends on `STR-002`.)*
2. **`STR-019`** — Implement live on-read Makeable computation, `REV-002 [D3]` brand-name search SQL/domain engine (`home-bar-app:src/modules/catalog/makeable.ts`), and all five `CTR-003` in-process projections (`home-bar-app:src/modules/catalog/projections.ts`). *(Depends on `STR-018`.)*
3. **`STR-020`** — Implement `CTR-003` read service (`home-bar-app:src/modules/catalog/read-service.ts`) and read Route Handlers (`GET /api/v1/cocktails[/{cocktailId}]`, `/ingredients[/{ingredientId}]`, `/bottles`) with OpenAPI 3.1 registration. *(Depends on `STR-003`, `STR-009`, `STR-019`.)*
4. **`STR-021`** — Implement `CTR-004` mutation service (`home-bar-app:src/modules/catalog/write-service.ts`) and Cocktail/Ingredient/Bottle write Route Handlers with `expectedReviewCount` race guards, `FOR UPDATE` last-bottle revert, and `409 REFERENCE_CONFLICT` protection. *(Can execute in parallel with `STR-020`; depends on `STR-003`, `STR-009`, `STR-015`, `STR-019`.)*
5. **`STR-022`** — Implement sole HTTP/OpenAPI Cocktail Photo gallery service (`home-bar-app:src/modules/catalog/photo-service.ts`) and Route Handlers (`POST`/`PATCH`/`PUT .../order`/`DELETE /api/v1/cocktails/[cocktailId]/photos*`) with out-of-tx `processAndUploadCocktailPhoto`, deferred `+1` `displayOrder` shift, and atomic Hero Photo auto-promotion. *(Can execute in parallel with `STR-020`/`STR-021`; depends on `STR-003`, `STR-009`, `STR-013`, `STR-015`, `STR-018`.)*
6. **`STR-023`** — Build mobile-first (`360px`+, `< 2.0s` 4G LCP) RSC Catalog Viewer (`src/app/(catalog)/page.tsx`) and Cocktail Detail (`src/app/(catalog)/cocktails/[cocktailId]/page.tsx`) UIs. *(Depends on `STR-009`, `STR-020`.)*
7. **`STR-024`** — Build mobile-first (`360px`+) Co-Host Cocktail Curation & Photo Gallery (`src/app/(admin)/admin/cocktails/page.tsx`) and On-Hand Inventory (`src/app/(admin)/admin/inventory/page.tsx`) UIs with `sessionStorage` draft preservation and confirmed deletion dialogs. *(Can execute in parallel with `STR-023`; depends on `STR-009`, `STR-020`, `STR-021`, `STR-022`.)*
8. **`VER-004`** — Execute full Vitest and Playwright verification suite (`home-bar-app:tests/catalog/*`) proving all `STR-018`–`STR-024` acceptance criteria and `REV-009 [D4]` Catalog & Inventory invariants pass with zero failures.

## Exit Criteria

- [ ] All seven child stories (`STR-018`–`STR-024`) implemented in `home-bar-app` and marked `done`.
- [ ] All `VER-004` automated Vitest (`tests/catalog/*.test.ts`) and Playwright (`tests/catalog/*.spec.ts`) verification tests pass against PostgreSQL 16 and local `MediaBlobStore` with `0` errors and `0` skipped cases.
- [ ] `GET /api/v1/openapi.json` publishes every `CTR-003` and `CTR-004` route—including sole OpenAPI ownership of all `/api/v1/cocktails/{cocktailId}/photos*` operations—with complete Zod-generated request/response/error schemas.
- [ ] Playwright verifies `360px` zero horizontal overflow across Catalog Viewer, Cocktail Detail, Co-Host Curation, and Co-Host Inventory pages, and `< 2.0s` throttled 4G mobile LCP on the Catalog Viewer.
