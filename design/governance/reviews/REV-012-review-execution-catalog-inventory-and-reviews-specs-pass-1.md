---
id: REV-012
type: rev
title: "Review Execution Catalog, Inventory, and Reviews Specs Pass 1"
altitude: execution
status: resolved
verdict: changes_requested
owner: "@zalmb8"
updated: 2026-12-21
links:
  affects: [EPC-004, EPC-005, VER-004, VER-005, STR-018, STR-019, STR-020, STR-021, STR-022, STR-023, STR-024, STR-025, STR-026, STR-027, STR-028, STR-029] # Target design entity under review
  # informed_by: [SPK-001, ASM-001, QST-001, ADR-001]
---

# REV-012: Review Execution Catalog, Inventory, and Reviews Specs Pass 1

## Review Summary
Pass 1 audited the two epics, two verification harnesses and twelve stories against `ADR-001`–`ADR-004`, `NFR-001`–`NFR-004`, `CMP-002`/`CMP-003`, `CTR-003`–`CTR-005`, `DOM-003`–`DOM-005`, `docs/execution-design-plan.md`, and the sibling stories they import from. The domain rules are carried down faithfully: composite pinned-bottle FK, partial Hero index, deferrable `display_order`, last-bottle revert, `expectedReviewCount` guard, `ON DELETE RESTRICT`, all 7 `CTR-005` projections, retained hides, the non-oracle hard delete, and `400` `csrf_origin_mismatch` all match upstream.

The specs are not ready to execute. The Playwright gates in both harnesses select no test files (`B1`), one moderation path breaks a `DOM-005` invariant under concurrency (`G1`), and several cross-story interfaces and proofs disagree or are missing (`G2`–`G13`).

## Blockers (Must Fix)
- **[B1] The Playwright gates in `VER-004` and `VER-005` cannot run as written, so `360px` and `< 2.0s` LCP are unproven.**
  - `STR-001` sets `testMatch: "**/*.e2e.spec.ts"` in `playwright.config.ts`. `VER-004` runs `tests/catalog/catalog-ui.spec.ts` (`T27`–`T30`) and `VER-005` runs `tests/reviews/reviews-ui.spec.ts` (`T22`–`T24`). Neither name matches, so Playwright finds no tests. `VER-006` already uses `*.e2e.spec.ts`.
  - `STR-001` defines no `webServer`, and neither harness builds or starts the app. The LCP threshold therefore has no defined server mode (a dev server and a production build give very different results).
  - Neither command passes `--project=mobile-360`, so the `360 × 800` cases would also run in the `display-1080p` project.
  - **Fix:** rename both files to `*.e2e.spec.ts` in the harnesses and everywhere else they are cited (`EPC-005`, `STR-023`, `STR-024`, `STR-029`); add explicit build and start steps (or a `webServer` in `STR-001`) against the test database; pass `--project=mobile-360`. The same naming should be checked in `VER-002` and `VER-003`, which are outside this review.

## Gaps & Inconsistencies

### Concurrency and data integrity
- **[G1] `STR-028` `bulkRemoveUserReviews` takes no lock, which breaks `DOM-005` Invariant 2.** Every other mutation calls `lockReviewPair`, and Invariant 2 requires it of all mutations touching `reviews` or `review_hides`. Step 1 of the guest purge deletes Reviews and then hides without it.
  - A concurrent `PUT .../reviews/me` that has already read a retained hide can insert a `hidden` Review after both deletes, leaving a hidden Review with no tombstone.
  - A concurrent `POST .../hide` can leave a tombstone behind after the purge has reported success.
  - **Fix:** specify a per-author lock that `lockReviewPair` callers also take in a fixed order (locking only the pairs that exist at purge time misses new pairs), and add a `VER-005` case; `T11` covers only a single pair.
- **[G2] Foreign-key races return `500` instead of a defined error.**
  - `STR-021` pre-checks `ingredientId` and `pinnedBottleId`, but only maps `23505`. An ingredient or bottle deleted between the check and the insert raises `23503`; map it to `422 VALIDATION_ERROR`.
  - `STR-027` maps `23503` only for `cocktail_id`. A concurrent Step 2 purge (`STR-011`) raises it on `author_user_id`; map it to a defined code such as `401 GOOGLE_AUTH_REQUIRED`.
  - **Fix:** map by constraint name in both stories and add one race case to each harness.
- **[G3] `STR-027` and `STR-028` make lookups outside their own transaction.** Both call `getCocktailSummary(cocktailId)` inside a transaction without passing `tx`, although `STR-019` accepts `txOrDb`. `getUserProfilePublic` (`STR-007`) has no executor parameter at all. Each call takes a second pool connection while a lock is held, which can exhaust the pool under load and reads outside the transaction's view.
  - **Fix:** pass `tx` to `getCocktailSummary`, and either add `txOrDb` to the `STR-007` helpers or move those reads before or after the transaction.

### Cross-story interfaces and ownership
- **[G4] `STR-023` and `STR-029` contradict each other on the embedded Review section.**

  | Point | `STR-023` | `STR-029` |
  | :--- | :--- | :--- |
  | Page prop | `initialPage` | `initialReviewsPage` |
  | Viewer prop | `principalType` | `viewerMode: "guest_pass" \| "authenticated"` |
  | Initial page size | `limit: 20` | `limit: 50`, then "Load more" with `limit=50` |

  Both stories also claim to wire the section into `src/app/(catalog)/cocktails/[cocktailId]/page.tsx`. If "Load more" starts at offset `50` after a 20-row first page, 30 Reviews are skipped.
  - **Fix:** define one prop contract and one page size, derive the next offset from the rows already loaded, and give the wiring to `STR-029` alone.
- **[G5] The epic dependency order is incomplete or circular.**
  - `STR-023` uses `listVisibleReviews` (`STR-026`) and `<CocktailReviewsSection />` (`STR-029`), while `STR-029` depends on `STR-023`. `EPC-004` lists only `STR-009` and `STR-020` for `STR-023`.
  - `EPC-004` says `STR-021` can run in parallel with `STR-020`, but `STR-021` returns `STR-020`'s `getCocktailDetail` and edits the same Cocktail and Ingredient route files.
  - **Fix:** ship `STR-023` with a placeholder slot (this also resolves the ownership question in `G4`), run `STR-021` after `STR-020`, and list its `STR-013` dependency (`buildCocktailPhotoKeys`).
- **[G6] Auth and idempotency interfaces do not match `STR-009`.**
  - `STR-009` returns `rateLimitHeaders`. `STR-020`–`STR-022` use that name, but `STR-027` and `STR-028` read `auth.rateLimit`.
  - `STR-027` reads `auth.setCookieHeaders`, which `STR-009` does not name in `AuthContext`. Clearing a stale `hb_identity` depends on it.
  - `STR-021` calls `withIdempotencyKey`, which `STR-009` never names or types. `STR-009` fingerprints the raw body, while `STR-022` needs a hash of normalized fields plus the file's SHA-256, with no way to supply it.
  - **Fix:** use one field name, and have `STR-009` publish the full `AuthContext` type and an idempotency function that accepts a caller-supplied request hash.
- **[G7] Server Component pages have no defined way to authenticate.** `STR-023`, `STR-024` and `STR-029` call `authenticateRequest` from RSC pages, but it takes a `Request`, which pages do not receive. Pages also cannot emit `Set-Cookie` clears, and Next.js `redirect()` during render does not produce the `303` that `STR-023` and `VER-004 T27` require.
  - **Fix:** name one shared page-auth helper with its file and signature (most naturally in `STR-009`), state where stale cookies are cleared, and assert the status the chosen mechanism really returns.
- **[G8] Three smaller interface mismatches.**
  - `STR-019` lists `cocktailMatchesBrandSql` under Target Files but defines `cocktailMatchesBottleFilterSql`, which is the name `STR-020` imports.
  - `getCocktailDetail` has no signature. `STR-020` describes `404 NOT_FOUND` when the Cocktail is missing, `STR-023` expects `null`, and no parameter shows how a caller requests `totalReviewCount`.
  - `STR-024` shows `affectedMakeableCocktailCount` after a bottle delete, but `DELETE /api/v1/bottles/{bottleId}` in `CTR-004` and `STR-021` does not return it. Drop it from the delete toast rather than changing the approved contract.

### UI behavior with no source or owner
- **[G9] Cocktails and inventory beyond the first page are unreachable.** `STR-023` neither reads `offset` nor offers paging, so Cocktails past the default `50` never appear, while `NFR-004` sizes the household at up to `500`. `STR-024` loads inventory at `limit=100` and searches client-side, so later ingredients cannot be found, and the recipe picker loads `/ingredients?includeBottles=true` at the default `50`.
  - **Fix:** specify paging or server-side search for all three, with a seeded case above each limit.
- **[G10] Two UI requirements have nothing behind them.**
  - `STR-023` fills its filter chips from "live catalog facet values", but `CTR-003` and `STR-020` expose no facet query. Name an in-process query and its owning file.
  - `STR-024` wires `clearAllCatalogDrafts()` into the "app shell's logout action", and `VER-004 T30` tests it. `STR-001`'s shell renders only its children, and no story in the plan adds a Co-Host logout control. Assign one with a target file.

### Verification coverage
- **[G11] The harnesses do not consistently use the test database.** `STR-001` provides a disposable `postgres_test` service, which `VER-006` uses. `VER-004` and `VER-005` start `postgres` instead. `VER-004` also migrates and runs every suite without `DATABASE_URL="$TEST_DATABASE_URL"`, so it would seed and delete rows in the development database.
  - **Fix:** use the `VER-006` setup commands in both.
- **[G12] Brand search is not proven against PostgreSQL (`REV-009 D4`).** `VER-004 T5`–`T9`, including the full `REV-002 [D3]` truth table, are all in `makeable-and-brand-search.test.ts`, which the harness describes as a pure unit suite. The SQL that serves `GET /api/v1/cocktails` could be wrong while every one of these cases passes, and `T8`/`T9` describe HTTP and wildcard behavior a pure function cannot show.
  - **Fix:** repeat `T6`–`T9` through the route in `read-routes.integration.test.ts`.
- **[G13] Two required behaviors have no test.**
  - `T22` never asserts that no transaction or row lock is open while `processAndUploadCocktailPhoto` runs, which is the ordering `REV-009 S1` settled. Pause the upload and show that another write to the same Cocktail commits.
  - `CMP-002` requires `503` when the Review count fails during Cocktail deletion. `T14` covers only the `GET` routes; add the `DELETE` case with `0` rows removed.

## Suggestions (Non-Blocking)
- **[S1]** `STR-018` and `VER-004 T1` hard-code `drizzle/0003_catalog_and_inventory.sql`. `STR-006`, `STR-025` and `STR-030` allow "or next Drizzle Kit migration sequence"; use the same wording. Also state that the `DEFERRABLE` constraint and `pg_trgm` extension need hand-written SQL in the migration.
- **[S2]** `VER-004 T17` runs its Review arrivals in sequence. Add a truly concurrent Review insert against the `FOR UPDATE` delete, and check that the Promotion Mode override row cascades.
- **[S3]** `VER-004 T28` says "warm static cache" without saying whether Hero `thumb` images are cached. At `1.6 Mbps`, a few uncached `150 KB` images take most of the `2.0s` budget, so state it and the number of runs.
- **[S4]** `STR-028` hydrates Cocktail names with one `getCocktailSummary` call per distinct Cocktail, up to `100` per page. Join `cocktails` or add a batch lookup.
- **[S5]** `STR-020`, `STR-021` and `STR-028` each exceed the `1–3` file guideline in `skills/story-breakdown.md`. Consider splitting `STR-021` into Cocktail and inventory mutations.
- **[S6]** State how `matchedBottles[]` is filled when `q` and `brand` are both present, and reject `quantity` values that round to `0` or overflow the column with `422` rather than a database error.

## Resolution Log
| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Renamed Playwright suites to `catalog-ui.e2e.spec.ts` / `reviews-ui.e2e.spec.ts`, passed `--project=mobile-360`, and configured production standalone `webServer` against `postgres_test`. |
| G1 | Fixed | Added fixed-order per-author advisory lock (`lockAuthorReviews` before `lockReviewPair`) across `STR-027`/`STR-028` and added concurrent bulk-purge race test to `VER-005`. |
| G2 | Fixed | Mapped `23503` FK race errors by constraint name in `STR-021` (`422`) and `STR-027` (`401 GOOGLE_AUTH_REQUIRED`) + race tests in `VER-004`/`VER-005`. |
| G3 | Fixed | Passed `tx` into `getCocktailSummary`/`getCocktailSummaries` and `getUserProfilePublic`/`getUserProfilesPublic` across `STR-007`/`STR-019`/`STR-027`/`STR-028`. |
| G4 | Fixed | Standardized `<CocktailReviewsSection initialReviewsPage viewerMode />` with `limit = 50` and offset from `items.length`, wired solely by `STR-029` into `STR-023`'s placeholder slot. |
| G5 | Fixed | Broke `STR-023`↔`STR-029` cycle via placeholder slot, ordered `STR-021` after `STR-020`, and listed `STR-013` prerequisite. |
| G6 | Fixed | Aligned `auth.rateLimitHeaders`, `auth.setCookieHeaders`, `hardBanReason`, and `withIdempotencyKey`/`lookupIdempotencyKey` (zero open DB tx during `STR-022` `sharp`/R2 upload). |
| G7 | Fixed | Adopted `STR-009` `authenticatePage` in `STR-023`/`STR-024`/`STR-029` and updated `VER-004` `T27` for `307`/`303` redirect with zero Cocktail HTML. |
| G8 | Fixed | Standardized `cocktailMatchesBottleFilterSql`, published `getCocktailDetail` signature (`CocktailDetail \| null`), and removed `affectedMakeableCocktailCount` from `STR-024`'s bottle-delete toast. |
| G9 | Fixed | Added server-backed pagination/search for `> 50` Cocktails and `> 100` ingredients in `STR-023`/`STR-024` + `VER-004` coverage. |
| G10 | Fixed | Added `getCatalogFilterFacets()` in `STR-020` and wired `STR-024` `clearAllCatalogDrafts()` into `STR-012` `AppHeader.tsx` (which also clears `hb_draft:*` directly). |
| G11 | Fixed | Updated `VER-004` and `VER-005` to start `postgres_test` (`--wait`) with explicit `DATABASE_URL="$TEST_DATABASE_URL"`. |
| G12 | Fixed | Repeated `VER-004` `T6`–`T9` brand-search truth table through real HTTP routes against PostgreSQL in `read-routes.integration.test.ts`. |
| G13 | Fixed | Added paused-upload out-of-tx concurrency proof and `DELETE /api/v1/cocktails/{id}` `503` Review-count failure test to `VER-004`. |
| S1 | Fixed | Replaced hardcoded migration number with merge-order Drizzle Kit naming + hand-written SQL notes in `STR-018`/`VER-004`. |
| S2 | Fixed | Added truly concurrent Review insert vs `FOR UPDATE` Cocktail delete + Promotion override cascade assertion in `VER-004` `T17`. |
| S3 | Fixed | Clarified `VER-004` `T28` 4G LCP cache state (cold HTML, warm static assets, uncached Hero `thumb`, median of 3 runs `< 2.0s`). |
| S4 | Fixed | Added batch `getCocktailSummaries(cocktailIds, tx)` in `STR-019` consumed by `STR-028` moderation queue. |
| S5 | Deferred | Optional story splits deferred to avoid churning pre-scaffolded IDs; existing stories stay cleanly scoped by domain module. |
| S6 | Fixed | Specified `q` + `brand` `matchedBottles[]` semantics in `STR-020` and `0.001..9999.999` `quantity` bounds (`422`) in `STR-021`. |
| REV-009 D1 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
| REV-009 D4 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
