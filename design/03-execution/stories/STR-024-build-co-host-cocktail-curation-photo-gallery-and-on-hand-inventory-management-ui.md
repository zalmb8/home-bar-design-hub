---
id: STR-024
type: str
title: "Build Co-Host Cocktail Curation, Photo Gallery, and On-Hand Inventory Management UI"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-003, CTR-004]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-024: Build Co-Host Cocktail Curation, Photo Gallery, and On-Hand Inventory Management UI

## Goal

Build the folded, mobile-first (`360px`+ zero horizontal scroll) Co-Host **Cocktail Curation & Photo Gallery** (`/admin/cocktails`) and **On-Hand Inventory Management** (`/admin/inventory`) pages, featuring constrained pinned-bottle pickers, `10 MB` client-guarded photo uploads with retryable `503` backpressure handling, accessible gallery reordering and Hero toggling, `expectedReviewCount` confirmed Cocktail deletion dialogs, fast 1-tap `In Stock` / `Out of Stock` inventory toggles with last-bottle warnings, and `sessionStorage` mid-edit session-expiry draft preservation and cleanup.

## Scope

**In Scope:**

- Server-rendered Co-Host Cocktail Curation page (`home-bar-app:src/app/(admin)/admin/cocktails/page.tsx`) restricted strictly to `COHOST_BROWSER`.
- Server-rendered Co-Host On-Hand Inventory page (`home-bar-app:src/app/(admin)/admin/inventory/page.tsx`) restricted strictly to `COHOST_BROWSER`.
- Selective client components under `home-bar-app:src/components/catalog/admin/`:
  - `CocktailEditorForm.tsx`: Create/edit Cocktail form (`POST`/`PUT`/`PATCH /api/v1/cocktails[/{id}]`) with structured Recipe Item editor whose optional **Pinned Stocked Bottle** `<select>` is strictly constrained to bottles belonging to the selected Canonical Ingredient (`FLW-001`, `conceptual-domain.md` Rule 2).
  - `CocktailGalleryManager.tsx`: Multi-photo uploader (`<= 10 MB` client pre-check, `20`-photo cap, `POST .../photos` with inline validation & retryable `503` backpressure notice preserving unsaved form state), accessible drag + button reordering (`PUT .../photos/order`), one-tap `"Set as Hero"` & `altText` editor (`PATCH .../photos/{id}`), and photo deletion reflecting automatic Hero promotion (`DELETE .../photos/{id}`).
  - `DeleteCocktailDialog.tsx`: Confirmed destructive deletion modal querying fresh `totalReviewCount` (`GET /api/v1/cocktails/{id}`), sending `DELETE /api/v1/cocktails/{id}?confirmDeleteReviews=true&expectedReviewCount=<n>` (or `?expectedReviewCount=0`), and auto-refreshing its displayed count when a mid-dialog Review triggers `409 CONFIRMATION_REQUIRED` (`REV-004 [D6]`).
  - `InventoryManager.tsx`: Fast mobile-first 1-tap `In Stock` / `Out of Stock` toggles for direct ingredients (`PUT /api/v1/ingredients/{id}/stock`) and Stocked Bottles (`PUT /api/v1/bottles/{id}/stock`), clear `Direct` vs. `Bottle-Derived` badges, ingredient/bottle create/edit/delete forms, explicit last-bottle `DirectOutOfStock` warning dialog, `409 REFERENCE_CONFLICT` referencing-cocktail list, and immediate `affectedMakeableCocktailCount` feedback.
  - `draft-storage.ts`: `sessionStorage` unsaved draft persistence for `401 COHOST_SESSION_EXPIRED` mid-edit recovery plus mandatory cleanup on save, discard, explicit logout, or `403 FORBIDDEN_COHOST_REQUIRED` (`CMP-002`).

**Out of Scope:**

- Co-Host Guest Access, Displays, API Tokens (`/admin/access`, `/admin/displays`, `/admin/tokens` — `STR-012`), Export (`/admin/export` — `STR-017`), Moderation (`/admin/moderation` — `STR-029`), and Promotion Settings (`/admin/promotion` — `STR-034`).
- Backend mutation endpoints (owned by `STR-021`, `STR-022`).

## Target Files / Modules

- `home-bar-app:src/app/(admin)/admin/cocktails/page.tsx` — Co-Host Cocktail Curation & Photo Gallery admin page.
- `home-bar-app:src/app/(admin)/admin/inventory/page.tsx` — Co-Host On-Hand Inventory admin page.
- `home-bar-app:src/components/catalog/admin/` — Client components (`CocktailEditorForm.tsx`, `CocktailGalleryManager.tsx`, `DeleteCocktailDialog.tsx`, `InventoryManager.tsx`, `draft-storage.ts`).
- `home-bar-app:src/components/shell/AppHeader.tsx` — Used, not restructured: `STR-012` owns it; this story only registers `clearAllCatalogDrafts()` with its logout cleanup callback registry.

## Implementation Details

1. **Server-Side `COHOST_BROWSER` Gate & Mobile-First `360px`+ Baseline (`NFR-001`, `NFR-002`, `STR-009`):**
   - Both `/admin/cocktails/page.tsx` and `/admin/inventory/page.tsx` export `dynamic = "force-dynamic"` and call `STR-009` `authenticatePage` before querying data:
     ```ts
     const COHOST_PAGE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER"],
       isCoHostOnly: true,
       isPromotionRoute: false,
       isCheckIn: false,
       failureMode: "html_gate_redirect",
     } satisfies RoutePolicy;
     ```
   - Unauthenticated callers are redirected (`307`/`303`) to `/gate`; non-Co-Host Bar Guests (`403`) are redirected to `/`, with zero admin data or `totalReviewCount` leaked. Server Components never emit `Set-Cookie`.
   - All layouts target `360px` minimum viewport width (`document.documentElement.scrollWidth <= 360`), `>= 44px` tap targets on every toggle, button, select, and drag/reorder arrow, and stacked mobile cards expanding cleanly on wider screens.

2. **Mid-Edit Session-Expiry `sessionStorage` Draft Manager (`draft-storage.ts`, `CMP-002`, `FLW-001`, `NFR-001`):**
   - Persist serializable form fields (Cocktail metadata + `recipeItems`, Canonical Ingredient form, Stocked Bottle form — strictly excluding credentials, tokens, and binary `File` blobs) under `sessionStorage` keys prefixed with `hb_draft:` (e.g., `hb_draft:cocktail:new`, `hb_draft:cocktail:<id>`, `hb_draft:inventory:new-ingredient`, `hb_draft:inventory:new-bottle:<ingredientId>`).
   - On page/form mount: if a matching `hb_draft:*` snapshot exists, restore fields cleanly and display a subtle `"Restored unsaved draft"` banner with a `"Discard draft"` button.
   - On any API mutation returning **`401 COHOST_SESSION_EXPIRED`**: preserve the `sessionStorage` draft, display a prominent non-destructive banner *"Your Co-Host session expired. Sign in with Google to continue where you left off."* with a link to `/auth/google/start?returnTo=<encodedCurrentPath>`.
   - **Mandatory Draft Cleanup:**
     - Clear the specific `hb_draft:*` key on successful `2xx` save or explicit `"Discard draft"`.
     - Export `clearAllCatalogDrafts()` removing every `hb_draft:*` key from `sessionStorage`; invoke it immediately whenever ANY API call returns **`403 FORBIDDEN_COHOST_REQUIRED`** (e.g., email removed from `COHOST_ALLOWLIST`) and register it with the logout cleanup callback registry of `STR-012`'s `src/components/shell/AppHeader.tsx` so it runs on Co-Host logout (`POST /api/v1/auth/logout`).

3. **Co-Host Cocktail Curation & Recipe Editor (`src/app/(admin)/admin/cocktails/page.tsx` + `CocktailEditorForm.tsx`):**
   - Lists all household Cocktails (`makeableOnly=false`) with server-side search (`q`) and `limit=50`/`offset` pagination, Makeable/Unavailable badge, photo count, `"New Cocktail"` button, `"Edit"` action, and `"Delete"` action.
   - Structured editor fields matching `CTR-004` / `DOM-003`: `name` (`1..120`), `description` (`<= 500`), dynamic ordered `preparationSteps` (`>= 1` step, add/remove/move), `preparationNotes` (`<= 1000`), `attribution` (`<= 200`), `baseSpirit`, `flavorProfiles` chips (`<= 10`), and `tags` chips (`<= 15`).
   - **Recipe Items Editor (`conceptual-domain.md` Rule 2):**
     - Each row selects a `CanonicalIngredient` through a searchable picker backed by `GET /api/v1/ingredients?includeBottles=true&q=<text>&limit=50&offset=<n>` (debounced `200ms`, with `"Load more"` while `hasMore`), so ingredients beyond the first page are selectable; already-selected ingredients absent from the results are hydrated with `GET /api/v1/ingredients/{ingredientId}`. Each row also has `quantity` (numeric input; optional/blank allowed ONLY when `unit` matches `"top"`, `"rinse"`, `"to taste"`, or `"garnish"` — inline helper explains this rule), `unit`, optional `preparationNote`, `isRequired` toggle (default `true`), and row move/remove controls.
     - **Constrained Pinned Bottle Picker:** Displays `<select>` containing `"Any in-stock bottle (generic)"` (`null`) plus **strictly** the `StockedBottle`s whose `ingredientId === row.ingredientId` (disabled/hidden when that ingredient has `0` bottles). Changing `ingredientId` immediately resets `row.pinnedBottleId = null` so invalid cross-ingredient pins cannot be submitted from the UI.
   - Submits `POST /api/v1/cocktails` (create) or `PUT /api/v1/cocktails/{cocktailId}` (edit) with `credentials: "same-origin"`, surfacing `409 DUPLICATE_RESOURCE` and `422 VALIDATION_ERROR` (`details.fields`) inline without discarding form state.

4. **Co-Host Photo Gallery Manager (`CocktailGalleryManager.tsx`, `CTR-004`, `FLW-001`):**
   - Enabled once a Cocktail exists (shows prompt *"Save cocktail first to add photos"* on unsaved `"New Cocktail"` drafts).
   - **Upload Controls & Client `10 MB` Guard:**
     - Multi-file picker (`accept="image/jpeg,image/png,image/webp,image/heic,image/heif"`, `multiple`) showing current gallery count (`N / 20`) and disabling upload when `photos.length >= 20`.
     - Before uploading each selected `File`, verify `file.size <= 10_485_760` (`10 MB`): oversized files fail immediately client-side with an actionable inline error (*"`<filename>` exceeds the 10 MB limit"*) without clearing unsaved Cocktail form fields or aborting valid sibling files.
     - Uploads each valid file via `POST /api/v1/cocktails/{cocktailId}/photos` (`FormData` with `file` and optional `altText`).
     - Handles server `413`/`415`/`422` inline (preserving all unsaved form fields), `429 RATE_LIMITED` (`Retry-After`), and **`503 SERVICE_UNAVAILABLE` (`Retry-After: 5` semaphore backpressure)** with a clear non-destructive `"Image processor busy — retry in 5s"` notice and one-tap `"Retry"` button.
   - **Reorder, Hero Toggle & Delete:**
     - Displays gallery grid with `thumb` previews, `"Hero"` badge on the active Hero Photo, accessible **Move Earlier / Move Later** `>= 44px` buttons (plus optional pointer drag-and-drop) invoking `PUT /api/v1/cocktails/{cocktailId}/photos/order` with the full `{ photoIds }` permutation.
     - Non-Hero photos show a `"Set as Hero"` button calling `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` with `{ isHero: true }` (active Hero displays a locked `"Hero Photo"` badge — never an invalid un-Hero toggle).
     - Each photo provides an inline `altText` input (`<= 200` chars) saved via `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` (`{ altText }`).
     - Each photo provides a `"Delete"` button calling `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}`; updates gallery state immediately so if `promotedHeroPhotoId` is returned, the newly promoted Hero Photo receives the `"Hero"` badge live (`REV-002 [D1]`).

5. **Confirmed Destructive Cocktail Deletion Dialog (`DeleteCocktailDialog.tsx`, `REV-004 [D6]`):**
   - On clicking `"Delete"` for a Cocktail, fetches fresh `GET /api/v1/cocktails/{cocktailId}` to read authoritative Co-Host-only `totalReviewCount` (`visible + hidden`) and `photos.length`.
   - Renders a high-contrast confirmation modal stating: *"Permanently delete `<name>`? This will also permanently remove `<totalReviewCount>` review(s) (including any hidden reviews) and `<photoCount>` photo(s)."*
   - On confirm: sends `DELETE /api/v1/cocktails/{cocktailId}?confirmDeleteReviews=true&expectedReviewCount=${totalReviewCount}` (when `totalReviewCount >= 1`) or `DELETE /api/v1/cocktails/{cocktailId}?expectedReviewCount=0` (when `totalReviewCount === 0`).
   - **Concurrent-Review Race Handling:** If the API responds **`409 CONFIRMATION_REQUIRED`**, updates the modal state with `error.details.reviewCount` and `error.details.photoCount`, displays a prominent warning (*"New review activity detected! Updated count: `<newCount>` review(s). Confirm again to permanently delete."*), and re-enables confirm with the refreshed `expectedReviewCount`.

6. **Co-Host On-Hand Inventory Management (`src/app/(admin)/admin/inventory/page.tsx` + `InventoryManager.tsx`, `DOM-004`):**
   - Loads the first page (`includeBottles=true&limit=50`) server-side via `listIngredients` for instant first paint. Search (`q`), category filter, and stock status filter (`All` / `In Stock` / `Out of Stock` → `inStock`) are **server-side** query parameters, with `Previous`/`Next` pagination on `offset`; changing a filter resets `offset` to `0`.
   - **Direct vs. Bottle-Derived Clarity (`DOM-004`):**
     - When `ingredient.stockMode === "direct"` (`bottleCount === 0`): renders a `>= 44px` **1-tap `In Stock` / `Out of Stock` toggle button** calling `PUT /api/v1/ingredients/{ingredientId}/stock` with optimistic loading state and rollback on error.
     - When `ingredient.stockMode === "bottle_derived"` (`bottleCount >= 1`): renders a read-only derived status pill (*"In Stock — 2 of 3 bottles"* or *"Out of Stock — 0 of 2 bottles"*) and never offers a direct parent toggle (preventing `422` confusion), while still allowing `name` and `category` edits (`PATCH /api/v1/ingredients/{ingredientId}`).
   - **Stocked Bottle Controls:**
     - Under each ingredient, lists every child `StockedBottle` with a **fast 1-tap `In Stock` / `Out of Stock` toggle** (`>= 44px` tap target calling `PUT /api/v1/bottles/{bottleId}/stock`), inline `note` display (`"wheat-based"`, `"smoky"`, etc.), edit button (`PATCH /api/v1/bottles/{bottleId}`), and delete button (`DELETE /api/v1/bottles/{bottleId}`).
     - **"+ Add Stocked Bottle"** inline form (`brandName`, `inStock` default `true`, optional `note`) calling `POST /api/v1/ingredients/{ingredientId}/bottles`.
     - **Last-Bottle Warning (`DOM-004` Invariant 2):** Deleting a bottle when `ingredient.bottleCount === 1` opens a confirmation prompt warning: *"Deleting the last bottle under `<ingredient.name>` will revert `<ingredient.name>` to direct tracking and default it to Out of Stock."*
   - **Affected Makeable Feedback & `409 REFERENCE_CONFLICT` Guidance (`FLW-001`):**
     - After every stock toggle or bottle add, displays a brief accessible live toast (`role="status"`) reporting `affectedMakeableCocktailCount` (e.g., *"Stock updated — 2 cocktails changed Makeable status."*). Bottle delete returns no such count (`CTR-004`, `STR-021`), so its toast only confirms the deletion and any `revertedToDirectOutOfStock`.
     - When deleting an ingredient or pinned bottle fails with **`409 REFERENCE_CONFLICT`**, renders an inline callout listing every Cocktail in `error.details.referencingCocktails` (and `stockedBottleCount` if non-zero) with links to edit them on `/admin/cocktails`.

## Acceptance Criteria

- [ ] `/admin/cocktails` and `/admin/inventory` enforce `COHOST_BROWSER` server-side (zero admin HTML/data leaked to unauthenticated users or Bar Guests) and render at `360px` width with `document.documentElement.scrollWidth <= 360` and `>= 44px` touch controls.
- [ ] `CocktailEditorForm` constrains the pinned `StockedBottle` picker strictly to bottles of the selected `CanonicalIngredient`, resets `pinnedBottleId` when `ingredientId` changes, and allows blank `quantity` strictly for unmeasured units.
- [ ] `CocktailGalleryManager` rejects `> 10 MB` files client-side without clearing unsaved form fields, displays retryable `503` backpressure notices cleanly, reorders via `PUT .../photos/order`, sets Hero via `PATCH` (never offering un-Hero), and updates the Hero badge immediately to `promotedHeroPhotoId` on Hero deletion.
- [ ] `DeleteCocktailDialog` displays fresh `totalReviewCount`, submits `?confirmDeleteReviews=true&expectedReviewCount=<n>` (or `?expectedReviewCount=0`), and updates its count cleanly if a mid-dialog Review returns `409 CONFIRMATION_REQUIRED`.
- [ ] `InventoryManager` supports 1-tap `In Stock` / `Out of Stock` toggles for direct ingredients and Stocked Bottles, displays `Direct` vs. `Bottle-Derived` badges accurately, warns before deleting the last bottle (`DirectOutOfStock` revert), surfaces `affectedMakeableCocktailCount` feedback, and displays `409 REFERENCE_CONFLICT` blocking Cocktails clearly.
- [ ] Co-Host Cocktail list, Inventory, and the recipe Ingredient picker search and paginate server-side, reaching records beyond `100` ingredients and `50` cocktails.
- [ ] Unsaved Cocktail/Ingredient/Bottle drafts persist in `sessionStorage` across `401 COHOST_SESSION_EXPIRED` Google re-auth, restore cleanly upon return, and clear immediately upon save, explicit discard, logout, or `403 FORBIDDEN_COHOST_REQUIRED`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Co-Host selects a `12 MB` photo in `CocktailGalleryManager` while Cocktail form has unsaved edits | Client pre-check rejects the `12 MB` file with inline message; all unsaved Cocktail text and `recipeItems` stay intact. |
| Photo upload hits `503 SERVICE_UNAVAILABLE` (`Retry-After: 5`) during heavy concurrent uploads | Displays inline `"Image processor busy — retry in 5s"` notice with one-tap `"Retry"` button; unsaved form fields remain intact. |
| Guest submits a Review while Co-Host has `DeleteCocktailDialog` open showing `0` Reviews | `DELETE ...?expectedReviewCount=0` returns `409 CONFIRMATION_REQUIRED` (`details.reviewCount: 1`); dialog stays open, updates warning to `1 review`, and requires re-confirmation with `confirmDeleteReviews=true&expectedReviewCount=1`. |
| Co-Host session expires (`401 COHOST_SESSION_EXPIRED`) when clicking Save on `/admin/cocktails` | Preserves form state in `sessionStorage`, renders re-auth prompt linking to `/auth/google/start?returnTo=/admin/cocktails`, and restores draft upon return. |
| Co-Host email is removed from `COHOST_ALLOWLIST` mid-edit (`403 FORBIDDEN_COHOST_REQUIRED`) | `clearAllCatalogDrafts()` immediately wipes all `hb_draft:*` `sessionStorage` entries and displays non-admin notice. |
| Co-Host tries to delete a Stocked Bottle pinned by `"Empress French 75"` | Server returns `409 REFERENCE_CONFLICT`; UI displays `"Cannot delete — pinned by: Empress French 75"` with link to `/admin/cocktails`. |
| `registerDraftCleanup` resilience & gate sign-out drafts *(routed from `STR-012` review `COR-N3`, `SEC-N1`)* | Cover `registerDraftCleanup` callbacks throwing or returning rejected promises (ensuring remaining cleanups and `hb_draft:*` sweep still run), and keep `403 FORBIDDEN_COHOST_REQUIRED` draft wipe wired so a de-allowlisted Co-Host's drafts are cleared even if they sign out from `/gate`. |
| Bounded retry on `503 image_processing_timeout` *(routed from Wave 0A PR #79 review `RES-N3`)* | Never auto-loop retries on `503 SERVICE_UNAVAILABLE` (`image_pipeline_busy` or `image_processing_timeout`); surface the retryable notice and let the Co-Host click the explicit `"Retry"` button manually. |

## Verification

- Story prerequisites: `STR-009`, `STR-012` (`AppHeader.tsx`), `STR-020`, `STR-021`, `STR-022`.
- Verified by `VER-004` Playwright E2E suite (`home-bar-app:tests/catalog/catalog-ui.e2e.spec.ts`, `--project=mobile-360`, Cases `T29`–`T30` and `T32`) testing `360px` zero horizontal scroll on `/admin/cocktails` and `/admin/inventory`, constrained pinned-bottle picker, `10 MB` client guard, `409 CONFIRMATION_REQUIRED` mid-dialog refresh, 1-tap inventory toggles + last-bottle warning, and `sessionStorage` draft restore/wipe.
