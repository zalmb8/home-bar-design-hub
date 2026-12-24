---
id: STR-023
type: str
title: "Build Mobile-First Catalog Viewer and Cocktail Detail UI"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-003]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-023: Build Mobile-First Catalog Viewer and Cocktail Detail UI

## Goal

Build the folded, guest-gated, mobile-first (`360px`+ zero horizontal scroll, `< 2.0s` 4G mobile LCP) Next.js React Server Component **Catalog Viewer** (`/`) and **Cocktail Detail** (`/cocktails/[cocktailId]`) interfaces, defaulting to currently **Makeable** Cocktails with a one-tap `"Show All Cocktails"` toggle, search/brand/facet filtering, clean 0-photo placeholders, `matchedBottles[]` and `availableBottles` notes, Promotion QR deep-link handling, server-backed pagination, and a `<CocktailReviewsSlot />` placeholder for the `CMP-003` Review section.

## Scope

**In Scope:**

- Server-rendered Catalog Viewer page (`home-bar-app:src/app/(catalog)/page.tsx`) calling `STR-020`'s `listCocktails` directly on the server (zero client fetch waterfall on initial paint) behind `STR-009` `authenticatePage(policy)` (`failureMode: "html_gate_redirect"`).
- Server-rendered Cocktail Detail page (`home-bar-app:src/app/(catalog)/cocktails/[cocktailId]/page.tsx`) calling `STR-020`'s `getCocktailDetail` directly on the server behind `authenticatePage(policy)`.
- Selective mobile-first UI components under `home-bar-app:src/components/catalog/`:
  - `CatalogFilterBar.tsx`: Makeable / `"Show All Cocktails"` toggle, search/brand input, and multi-value filter chips (`baseSpirit`, `flavorProfile`, `tag`) synced cleanly with URL searchParams.
  - `CocktailCard.tsx`: Gated `thumb` WebP image (`width`/`height` explicit for zero CLS, eager LCP on above-the-fold cards, `loading="lazy"` below the fold) or crisp inline SVG placeholder for 0-photo Cocktails, live `Aggregate Rating` (`"4.6 ★ (8)"` or `"Be the first to rate!"`), `matchedBottles[]` pills, and missing-required-item highlights.
  - `CocktailPhotoGallery.tsx`: Accessible mobile-friendly swipe/button gallery displaying `detail` WebP derivatives (`<= 300 KB`), explicit dimensions, and `altText` (falling back to Cocktail `name`).
  - `CocktailReviewsSlot.tsx`: Empty Review-section placeholder that `STR-029` replaces.
  - `AuthErrorNotice.tsx`: Non-blocking `role="status"` notice for `?authError=cancelled | expired | unavailable | failed` on both catalog pages (`STR-008`, `REV-010 G13`).
  - `UnavailableNoticeBanner.tsx` and `CatalogEmptyState.tsx`: Dismissible `/?notice=cocktail_unavailable` banner for deleted Promotion QR deep-links (`STR-010`) and friendly `0`-Makeable empty state with one-tap `"Show All Cocktails"` button (`FLW-002`).

**Out of Scope:**

- Root app shell and global navigation chrome (`src/app/layout.tsx`, owned by `EPC-001`).
- Locked House Code gate screen (`/gate`, owned by `EPC-002` `STR-012`).
- Co-Host Cocktail curation and On-Hand Inventory management pages (`/admin/cocktails`, `/admin/inventory`, owned by `STR-024`).
- The Review section, its data loading, and moderation UI (`src/components/reviews/*`, owned by `EPC-005` `STR-029`, which alone wires `<CocktailReviewsSection />` into the detail page). `STR-023` imports nothing from `src/components/reviews/` and calls no `CTR-005` function directly.

## Target Files / Modules

- `home-bar-app:src/app/(catalog)/page.tsx` — RSC Makeable Catalog Viewer (`/`) with filter facets, Makeable toggle, `matchedBottles[]`, and QR fallback notice.
- `home-bar-app:src/app/(catalog)/cocktails/[cocktailId]/page.tsx` — RSC Cocktail Detail view (`/cocktails/[cocktailId]`) with recipe, `availableBottles` notes, photo gallery, `aggregateRating`, and `<CocktailReviewsSlot />`.
- `home-bar-app:src/components/catalog/` — Selective UI components (`CatalogFilterBar.tsx`, `CocktailCard.tsx`, `CocktailPhotoGallery.tsx`, `CatalogEmptyState.tsx`, `UnavailableNoticeBanner.tsx`, `CocktailReviewsSlot.tsx`, `AuthErrorNotice.tsx`).

## Implementation Details

1. **Server-Side Guest Access Gate & Zero Data Leakage (`NFR-001`, `ADR-002`, `STR-009`):**
   - Both `/page.tsx` and `/cocktails/[cocktailId]/page.tsx` export `dynamic = "force-dynamic"` and call `authenticatePage` (`src/modules/access/page-auth.ts`, `STR-009`) **strictly before** any catalog query:
     ```ts
     const CATALOG_PAGE_POLICY = {
       allowedPrincipals: ["GUEST_PASS", "BAR_GUEST_AUTH_UNLOCKED", "COHOST_BROWSER"],
       isPromotionRoute: false,
       isCheckIn: false,
       failureMode: "html_gate_redirect",
     } satisfies RoutePolicy;
     ```
   - Unauthenticated visitors, expired/epoch-revoked Guest Passes, and `BAR_GUEST_AUTH_LOCKED` users are redirected to `/gate` by Next.js `redirect()` (`307`; `303` also acceptable) with zero Cocktail names, photo URLs, or Review text serialized into HTML or RSC flight payloads. Server Components never emit `Set-Cookie`; stale cookies are cleared by Route Handlers.
   - Active sole `DISPLAY_SESSION` (`hb_display`) without a user/guest session is rejected cleanly without leaking catalog HTML and without clearing `hb_display`.
   - Never render `totalReviewCount` on Catalog Viewer pages (reserved strictly for Co-Host `/admin/cocktails` in `STR-024`).

2. **Mobile-First Layout & `< 2.0s` 4G Mobile LCP Budget (`NFR-002`, `ADR-001`, `ADR-003`):**
   - Design strictly mobile-first for `360px` minimum viewport width (`document.documentElement.scrollWidth <= 360`, zero horizontal overflow on cards, filter chip rows using flex-wrap or overflow-contained rails, and `>= 44px` tap targets on every filter, toggle, link, and gallery control).
   - Server-render the full initial card grid and detail view via Next.js RSC (directly calling `read-service.ts`, zero client waterfall `useEffect` fetch on load) with minimal client JS hydrated only for interactive filter controls and photo gallery switching.
   - **Image performance & zero CLS (`DOM-003`, `ADR-003`):**
     - Catalog cards render `/api/v1/media/cocktails/${heroPhoto.id}/thumb` (`<= 150 KB` WebP) using persisted `thumb.width` and `thumb.height` attributes inside an explicit aspect-ratio container (`aspect-[4/3]` or native ratio) to eliminate layout shift.
     - First `2` cards above the fold set `loading="eager"` and `fetchPriority="high"`; cards at index `>= 2` set `loading="lazy"` and `decoding="async"`.
     - Detail page Hero image renders `/api/v1/media/cocktails/${heroPhoto.id}/detail` (`<= 300 KB` WebP) with `loading="eager"` and `fetchPriority="high"`; secondary gallery thumbnails use `thumb` with `loading="lazy"`.
     - 0-photo Cocktails (`heroPhoto === null`) render a lightweight inline SVG cocktail glass placeholder illustration matching the card aspect ratio (zero network overhead, `conceptual-domain.md` Rule 6).

3. **Catalog Viewer Page (`src/app/(catalog)/page.tsx` + `CatalogFilterBar.tsx` + `CocktailCard.tsx`):**
   - **Query State & Default View (`FLW-002`, `CTR-003`):**
     - Parse URL searchParams: `makeableOnly` (default `true` whenever omitted; `"false"` enables `"Show All Cocktails"`), `q`, `brand`, `baseSpirit` (multi), `flavorProfile` (multi), `tag` (multi), `sort` (default `"name"`, offering `"A–Z"`, `"Top Rated"` → `"-rating"`, `"Newest"` → `"-createdAt"`), `offset` (integer `>= 0`, default `0`; invalid values fall back to `0`), `notice`, and `authError`.
     - **Pagination:** call `listCocktails` with `limit: 50` and the parsed `offset`; render `>= 44px` `Previous` / `Next` links from `pagination.offset` and `pagination.hasMore`, preserving all other searchParams. Changing any filter, search, sort, or toggle resets `offset` to `0`. This keeps every Cocktail reachable up to the `NFR-004` household size of `500`.
     - Display a prominent segmented toggle **`Makeable Now`** vs. **`Show All Cocktails`** (`>= 44px` height) updating the URL searchParams via `router.replace`.
     - Provide an instant debounced (`200ms`) search input (`placeholder="Search cocktails, ingredients, or bottle brands..."`) wired to `q` (and optional brand-chip clearing when `?brand=` is active), plus collapsible/wrapped filter chips for `baseSpirit`, `flavorProfile`, and `tag` populated server-side from `STR-020`'s `getCatalogFilterFacets()`.
   - **Card Rendering (`CocktailCard.tsx`):**
     - Displays Hero `thumb` (or SVG placeholder), Cocktail `name`, truncated `description`, `baseSpirit`/top tags, and live `Aggregate Rating` formatted to one decimal (`"4.6 ★ (8)"` when `reviewCount > 0`, or `"Be the first to rate!"` when `reviewCount === 0` per `glossary.md`).
     - **`matchedBottles[]` Indicator (`REV-002 [D3]`):** Whenever `card.matchedBottles.length > 0`, renders compact bottle match badges showing each `brandName` with a clear `In Stock` (green) or `Out of Stock` (muted/amber under `"Show All Cocktails"`) indicator and `"Pinned"` tag when `isPinned === true`.
     - **Un-Makeable Highlight (`FLW-002`):** When `card.isMakeable === false` (in `"Show All Cocktails"`), displays a clear `"Missing"` badge listing `missingRequiredItems` names (`pinnedBottleName ?? ingredientName`).
   - **Empty States & QR Deep-Link Notice (`FLW-002`, `STR-010`):**
     - When `searchParams.notice === "cocktail_unavailable"`, render `UnavailableNoticeBanner` (`role="status"`): *"That cocktail is no longer available. Here is what we can make tonight."* with a dismiss button.
     - When `makeableOnly === true`, `items.length === 0`, and no search/facet filter is active: render a friendly empty state (*"No cocktails are currently makeable with the on-hand inventory."*) with a prominent one-tap **`Show All Cocktails`** button (`?makeableOnly=false`).
     - When `items.length === 0` due to active search/filters: render *"No cocktails match your filters."* with a **`Clear Filters`** button (and a secondary `"Search All Cocktails"` button if currently in Makeable-only mode).

4. **Cocktail Detail Page (`src/app/(catalog)/cocktails/[cocktailId]/page.tsx` + `CocktailPhotoGallery.tsx`):**
   - **Deleted & Un-Makeable QR Deep-Link Resilience (`FLW-002`, `CMP-002` Failure Modes):**
     - If `cocktailId` is malformed or `getCocktailDetail(cocktailId, { includeTotalReviewCount: false })` returns `null`, call Next.js `redirect("/?notice=cocktail_unavailable")` (zero dead-end 404 pages for guests).
     - If `cocktail.isMakeable === false`, render the full Cocktail detail view with a prominent top callout listing every missing required ingredient or pinned bottle (`missingRequiredItems`) and a one-tap **`Back to Makeable Cocktails`** link (`/`).
   - **Hero & Photo Gallery (`CocktailPhotoGallery.tsx`):**
     - Displays `detail` variant of the active photo (`photos[0]` or Hero first, then gallery order) with persisted `width`/`height` and `alt={photo.altText ?? cocktail.name}`.
     - When `photos.length > 1`, renders accessible `>= 44px` Prev/Next buttons and horizontally scrollable thumbnail strip (strictly overflow-contained inside its own wrapper so page `scrollWidth <= 360`) using `thumb` variants with `loading="lazy"`.
     - When `photos.length === 0`, renders the clean inline SVG placeholder.
   - **Recipe, Stocked Bottles & Preference/Allergen Notes (`FLW-002`, `glossary.md`):**
     - Lists `recipeItems` in `displayOrder ASC`: displays formatted `quantity` + `unit` (omitting quantity when `quantity === null` for `"top"`, `"rinse"`, `"to taste"`, `"garnish"`), `ingredient.name`, `preparationNote`, `"Optional"` badge when `!isRequired`, and clear visual indicator when `!isSatisfied`.
     - When `item.pinnedBottle !== null`: displays **"Requires bottle:"** `pinnedBottle.brandName`, its optional `note` (e.g., `"wheat-based"`), and `In Stock` / `Out of Stock` badge.
     - When `item.pinnedBottle === null && item.availableBottles.length > 0`: displays **"On hand:"** listing each `In Stock` `StockedBottle` `brandName` alongside its optional preference/allergen `note` (`glossary.md`).
   - **Preparation & Metadata:** Renders numbered `preparationSteps`, optional `preparationNotes`, optional `attribution`, discovery tags, and live `Aggregate Rating` (`"4.6 ★ (8)"` or `"Be the first to rate!"`).
   - **Review Section Placeholder:** renders `<CocktailReviewsSlot />` where the `CMP-003` section belongs. `STR-029` (which depends on this story) replaces it, so there is no circular dependency.

5. **Resilient Error Boundary:**
   - Provide clean route-group `error.tsx` fallback rendering a non-leaking `"Catalog temporarily unavailable"` message with a manual `"Retry"` button if PostgreSQL experiences a transient `503` error (`CMP-002` Failure Modes).

## Acceptance Criteria

- [ ] Unauthenticated visitors and expired/epoch-revoked Guest Passes requesting `/` or `/cocktails/[id]` are redirected (`307`/`303`) to `/gate` with zero Cocktail names, photo URLs, or Review text in the response.
- [ ] `/` defaults to `makeableOnly=true` (Makeable Cocktails only), provides a one-tap `"Show All Cocktails"` toggle (`makeableOnly=false`) highlighting `missingRequiredItems`, displays `matchedBottles[]` pills on brand/bottle matches, and renders a friendly empty state with one-tap `"Show All Cocktails"` when `0` Cocktails are Makeable.
- [ ] `/?notice=cocktail_unavailable` and direct navigation to a deleted `/cocktails/<deletedId>` display the non-blocking unavailable notice on the Makeable Catalog Viewer without a dead-end error page.
- [ ] `/cocktails/[cocktailId]` renders un-Makeable Cocktails cleanly with missing required items highlighted and a `"Back to Makeable Cocktails"` link, lists `availableBottles` and pinned bottles with preference/allergen notes, formats `aggregateRating` as `"X.Y ★ (N)"` or `"Be the first to rate!"`, and renders `<CocktailReviewsSlot />`.
- [ ] With more than `50` matching Cocktails, `Next`/`Previous` reach every one, filter changes reset `offset`, filter chips come from `getCatalogFilterFacets()`, and `?authError=` shows a non-blocking notice.
- [ ] Both `/` and `/cocktails/[cocktailId]` render at `360px` width with **`document.documentElement.scrollWidth <= 360`** (zero horizontal scroll), `>= 44px` interactive controls, explicit image `width`/`height` attributes, clean SVG placeholders for 0-photo Cocktails, and achieve **`< 2.0s` LCP** under throttled 4G mobile emulation (`NFR-002`).

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Guest scans a Promotion Mode QR for a Cocktail that was just deleted (`/?notice=cocktail_unavailable`) | Catalog Viewer renders Makeable Cocktails with a dismissible non-blocking notice banner; Guest Pass remains intact. |
| Guest opens `/cocktails/<id>` for a Cocktail that just became un-Makeable | Detail page loads normally, displays `"Currently Unavailable"` banner listing missing required items, and offers `"Back to Makeable Cocktails"`. |
| Cocktail has `0` photos (`heroPhoto: null, photos: []`) | Card and detail header render the crisp inline SVG placeholder with zero broken `<img>` tags or `/api/v1/media/*` 404 requests. |
| Cocktail has `0` visible Reviews (`aggregateRating: { averageRating: null, reviewCount: 0 }`) | Displays `"Be the first to rate!"` rather than `"0.0 ★"` or `"NaN"`. |
| Cocktail has long ingredient names, bottle notes, or multi-word tags at `360px` width | Text wraps cleanly (`break-words` / flex-wrap); `document.documentElement.scrollWidth <= 360` holds strictly. |
| PostgreSQL returns transient `503` during RSC render | Route error boundary displays non-leaking retryable notice without exposing SQL or stack traces. |
| Stale `authError` in Google sign-in retry `returnTo` *(routed from `STR-008` review `COR-N3`)* | Strip any existing `authError` query parameter when constructing `returnTo` for Google sign-in / retry links so a successful retry does not re-display the old notice. |
| Server-Component auth gate & `includeTotalReviewCount: false` *(routed from `STR-020` PR #82 review `SEC-N1`)* | `read-service.ts` in-process helpers do not authenticate; every RSC page must call `authenticatePage()` strictly BEFORE any `read-service.ts` query and always pass `includeTotalReviewCount: false` on Catalog Viewer pages. |
| Below-fold `AfterLoad` deferral for 4G LCP *(routed from `STR-023` PR #89 review `COR-N1`)* | Catalog cards at index `>= 2` mount their `loading="lazy"` `<img>` inside `AfterLoad.tsx` after `window` `load` (with a `<noscript>` fallback and fixed `4:3` box) so Chrome's lazy-image prefetch distance does not compete with above-the-fold Hero `thumb` LCP on throttled 4G (`< 2.0s` budget). |

## Verification

- Story prerequisites: `STR-009` (`authenticatePage`), `STR-020`.
- Verified by `VER-004` Playwright E2E suite (`home-bar-app:tests/catalog/catalog-ui.e2e.spec.ts`, `--project=mobile-360`, Cases `T27`–`T28` and `T31`) testing `360px` zero horizontal scroll, `< 2.0s` throttled 4G mobile LCP, Makeable default + `"Show All Cocktails"`, brand-search `matchedBottles[]`, 0-photo placeholder, `/?notice=cocktail_unavailable`, and Cocktail detail rendering.
