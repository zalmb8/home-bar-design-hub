---
id: STR-034
type: str
title: "Build Co-Host Promotion Mode Settings and Zero-Token Deck Preview UI"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-24
repos: [home-bar-app]
links:
  parent: [EPC-006]
  implements: [CMP-004, CTR-006]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# STR-034: Build Co-Host Promotion Mode Settings and Zero-Token Deck Preview UI

## Goal

Build the mobile-first (`360px`+) Co-Host Promotion Mode Settings & Zero-Token Deck Preview admin page (`src/app/(admin)/admin/promotion/page.tsx`) enabling Household Co-Hosts to edit rotation defaults, manage mutually exclusive pin/exclude overrides and `pinOrder` sequencing, resolve optional `409 CONFLICT` concurrent edits, and inspect the live server-assembled deck preview with explicit ineligible-pin badges and zero live Rolling QR Tokens.

## Scope

**In Scope:**

- Co-Host-gated Server Component route `home-bar-app:src/app/(admin)/admin/promotion/page.tsx` (`COHOST_BROWSER`, `isPromotionRoute: false`, `failureMode: "html_gate_redirect"`), working cleanly even when the Co-Host's browser also carries a paired `hb_display` cookie (`REV-009 [G1]`).
- Interactive settings form component `home-bar-app:src/components/promotion/PromotionSettingsManager.tsx`:
  - Rotation defaults form (`slideDurationSeconds` `[5, 60]`, `rotateCommentsWithinSlide`, `commentRotationSeconds` `[3, 20]`) with inline validation (no silent clamping).
  - Mutually exclusive 3-state Cocktail override controls (`Default | Pinned | Excluded`) over the full Cocktail catalog (`GET /api/v1/cocktails?makeableOnly=false`), plus drag-and-drop and accessible `44px` Move Up / Move Down / Unpin `pinOrder` reordering.
  - Optimistic concurrency (`expectedUpdatedAt`) submission to `PUT /api/v1/promotion/settings` with actionable `409 CONFLICT` resolution (`Reload Latest Settings` vs. `Overwrite with My Changes`).
- Live zero-token Deck Preview component `home-bar-app:src/components/promotion/PromotionDeckPreview.tsx`:
  - Renders `GET /api/v1/promotion/preview` slide order, `thumbUrl` Hero Photo previews, `keyIngredients[]`, `aggregateRating`, eligible `highRaterComments[]` (with gated avatars + deterministic initials fallback), a clearly labeled **non-scannable QR placeholder graphic**, and explicit `NOT_MAKEABLE` / `NO_HERO_PHOTO` warning badges for `ineligiblePinnedCocktails`.

**Out of Scope:**

- Server-side `GET`/`PUT /api/v1/promotion/settings` and `GET /api/v1/promotion/preview` route handlers (owned by `STR-031`).
- Unattended TV/tablet Promotion Mode Display Client (`/promotion`, owned by `STR-033`).
- Paired Display approval/revocation UI (`/admin/displays`, owned by `CMP-001` in `STR-012`).
- Calling `GET /api/v1/promotion/deck` or rendering any scannable Rolling QR Token on `/admin/promotion` (`NFR-001`).

## Story Dependencies

`STR-009` (`authenticatePage`), `STR-016` (gated media URLs), `STR-020` (`GET /api/v1/cocktails`), `STR-031` (settings and preview routes).

## Target Files / Modules

- `home-bar-app:src/app/(admin)/admin/promotion/page.tsx` — Co-Host-only (`COHOST_BROWSER`, `isPromotionRoute: false`) Server Component page shell.
- `home-bar-app:src/components/promotion/PromotionSettingsManager.tsx` — Rotation defaults form, mutually exclusive pin/exclude curation table/cards, drag + Move Up/Down `pinOrder` reordering, and `409 CONFLICT` / `422` handling.
- `home-bar-app:src/components/promotion/PromotionDeckPreview.tsx` — Zero-token live Deck Preview rendering `GET /api/v1/promotion/preview`, `thumbUrl` previews, non-scannable QR placeholder graphic, and `NOT_MAKEABLE` / `NO_HERO_PHOTO` ineligible-pin warnings.

## Implementation Details

1. **Server Auth Guard & `360px`+ Responsive Shell (`src/app/(admin)/admin/promotion/page.tsx`, `NFR-001`, `NFR-002`):**
   - Export `dynamic = "force-dynamic"` and `metadata = { title: "Promotion Mode Settings — Home Bar Admin", robots: { index: false, follow: false } }`.
   - Call `STR-009`'s `authenticatePage({ allowedPrincipals: ["COHOST_BROWSER"], isPromotionRoute: false, isCoHostOnly: true, isCheckIn: false, failureMode: "html_gate_redirect" } satisfies RoutePolicy)`. The page never emits `Set-Cookie` during render.
   - Because `isPromotionRoute: false`, a Co-Host who has also paired their own browser as a Promotion Display (`hb_display`) still accesses `/admin/promotion` without interruption (`REV-009 [G1]`). Non-Co-Host browsers receive `403`/redirect without any settings or catalog data serialized.
   - Mobile-first `360px`+ Tailwind layout (`document.documentElement.scrollWidth <= 360`, `>= 44px` touch targets on all toggles, inputs, and reorder buttons; stacked vertical layout on mobile transitioning to a 2-column settings + sticky preview layout on `lg:`+ screens).
   - Include a secondary link to `/admin/displays` (*"Manage Paired Displays"*) for quick navigation to display pairing and revocation (`STR-012`).
2. **Initial Hydration & Catalog Loading (`PromotionSettingsManager.tsx`):**
   - Load `GET /api/v1/promotion/settings`, `GET /api/v1/promotion/preview`, and the complete household Cocktail list (`GET /api/v1/cocktails?makeableOnly=false&limit=100`, automatically paging `offset` while `pagination.hasMore === true` so Co-Hosts can pin or exclude un-Makeable and 0-photo Cocktails per `DOM-006` Invariant 4).
   - Track `serverUpdatedAt: string` from `GET /api/v1/promotion/settings` (used as `expectedUpdatedAt` on save) and an `isDirty` flag so unsaved edits are clearly indicated.
3. **Rotation Defaults Controls (`DOM-006` Invariant 2):**
   - `slideDurationSeconds`: numeric input (`min=5, max=60`, step `1`, default `15`) with label `"Slide Duration (5–60 seconds)"`.
   - `rotateCommentsWithinSlide`: accessible checkbox/switch (`default true`) labeled `"Rotate High-Rater Comments within each slide"`.
   - `commentRotationSeconds`: numeric input (`min=3, max=20`, step `1`, default `5`) with label `"Comment Rotation Interval (3–20 seconds)"` — remains editable and persisted even when `rotateCommentsWithinSlide` is `false` (`DOM-006` §1). When `rotateCommentsWithinSlide === true && commentRotationSeconds >= slideDurationSeconds`, show a non-blocking informational hint: *"Comments only rotate within a slide when Comment Rotation Interval is shorter than Slide Duration."*
   - Validate integer bounds client-side without silently clamping (`< 5` / `> 60` or `< 3` / `> 20` shows inline field error and disables save or maps server `422 VALIDATION_ERROR` `details.fields` directly to the offending field).
4. **Mutually Exclusive Pin / Exclude Controls & `pinOrder` Reordering (`REV-002 [D2]`):**
   - **Cocktail Override List (with quick client search filter by Cocktail name):**
     - Each Cocktail row displays its `thumbUrl` (or clean placeholder when 0 photos), `name`, Makeable status pill (`Makeable` vs. `Missing Ingredients`), photo count pill (`No Hero Photo` when `photoCount === 0`), and a mutually exclusive 3-button segmented control (`role="radiogroup"`): **`Default` | `Pinned` | `Excluded`** (`>= 44px` tap targets).
     - Selecting **`Pinned`** removes `cocktailId` from `excludedCocktailIds` (if present) and appends it to `pinnedCocktailIds` (if not already present).
     - Selecting **`Excluded`** removes `cocktailId` from `pinnedCocktailIds` (if present) and adds it to `excludedCocktailIds`.
     - Selecting **`Default`** removes `cocktailId` from both arrays.
     - Structurally guarantees `pinnedCocktailIds ∩ excludedCocktailIds === ∅` and zero duplicates.
   - **Pinned Rotation Order Section (`pinnedCocktailIds`, `0..N-1`):**
     - Renders all currently pinned Cocktails in exact `pinOrder` order (`1.`, `2.`, ...).
     - Supports both pointer/HTML5 drag-and-drop reordering AND explicit accessible `44px` **Move Up** (`aria-label="Move <name> up"`), **Move Down** (`aria-label="Move <name> down"`), and **Unpin** buttons so reordering works reliably on `360px` touchscreens and keyboards.
     - Displays immediate amber warning badges on any pinned Cocktail currently ineligible (`NOT_MAKEABLE` → `"Missing required ingredients"`, `NO_HERO_PHOTO` → `"No Hero Photo"`), matching server `ineligiblePinnedCocktails`.
5. **Save Action, `409 CONFLICT` Resolution & Error Handling (`CTR-006`):**
   - Clicking **`"Save Promotion Settings"`** issues `PUT /api/v1/promotion/settings` (`credentials: "same-origin"`, `Content-Type: application/json`) with `{ rotationSettings, pinnedCocktailIds, excludedCocktailIds, expectedUpdatedAt: serverUpdatedAt }`.
   - **`200 OK`:** Updates `serverUpdatedAt = res.updatedAt`, clears `isDirty`, refreshes `GET /api/v1/promotion/preview`, and shows non-blocking status banner `"Settings saved. Paired displays will update within 60 seconds."`
   - **`409 CONFLICT` (`error.code === "CONFLICT"`):** Preserves the Co-Host's unsaved form draft and renders an actionable conflict banner displaying `error.details.currentUpdatedAt` with two buttons:
     - **`"Reload Latest Settings"`** — fetches fresh `GET /api/v1/promotion/settings` and `GET /api/v1/promotion/preview`, replacing draft state.
     - **`"Overwrite with My Changes"`** — resubmits `PUT /api/v1/promotion/settings` **without** `expectedUpdatedAt` (invoking `CTR-006`'s atomic last-write-wins path).
   - **`422 VALIDATION_ERROR`:** Maps `error.details.fields` inline to the relevant input/override control without discarding draft edits.
   - **`401 COHOST_SESSION_EXPIRED`:** Displays sign-in notice linking to `/auth/google/start?returnTo=/admin/promotion`.
   - **`503 SERVICE_UNAVAILABLE` / network error:** Preserves unsaved draft edits and shows a retryable error banner (`CMP-004` Failure Modes).
6. **Zero-Token Live Deck Preview (`PromotionDeckPreview.tsx`, `FLW-004`, `NFR-001`):**
   - Fetches **exclusively** `GET /api/v1/promotion/preview` (`credentials: "same-origin"`); **NEVER** calls `GET /api/v1/promotion/deck` and **NEVER** renders a scannable QR code.
   - Renders summary header with `eligibleCount` (`"N eligible slides"`), `excludedCount` (`"M excluded"`), and a `"Refresh Preview"` button.
   - **Ineligible Pinned Cocktails Warning Panel:** When `preview.ineligiblePinnedCocktails.length > 0`, displays a prominent amber callout listing each withheld pinned Cocktail (`name`, `#pinOrder + 1`) with explicit pill badges for `NOT_MAKEABLE` (`"Not Makeable"`) and `NO_HERO_PHOTO` (`"No Hero Photo"`) and explanatory text: *"Saved pins stay active and appear automatically once all required ingredients are In Stock and a Hero Photo is set."*
   - **Ordered Slide Cards (`preview.slides`):** Renders each slide in exact server rotation order (`1..N`):
     - `heroPhoto.thumbUrl` via `<img src={slide.heroPhoto.thumbUrl} alt={slide.name} loading="lazy" />`
     - `name`, optional `"Pinned"` badge when `slide.isPinned === true`, `keyIngredients[]` pills, `aggregateRating` (`4.7 ★ (6)` or `"Be the first to rate!"`), and `highRaterComments[]` preview (rendering `authorAvatarUrl` or deterministic initials badge).
     - **Non-Scannable QR Placeholder Graphic:** Decorative non-scannable SVG box labeled `"QR Placeholder — live Rolling QR codes are generated only on paired displays"` (defensively asserting `slide.qrUrl === null && preview.standbyQrUrl === null && preview.qrTokenExpiresAt === null`).
   - **0-Eligible-Slides Preview State:** When `preview.slides.length === 0`, displays a preview card of the Standby Welcome Screen (with non-scannable QR placeholder) so the Co-Host sees what paired displays will show until a Makeable Cocktail has a Hero Photo.

## Acceptance Criteria

- [ ] `/admin/promotion` is restricted server-side to `COHOST_BROWSER` (including Co-Host browsers paired with `hb_display` per `REV-009 [G1]`), blocks non-Co-Host browsers with zero leaked data, and renders at `360px` viewport width with zero horizontal overflow (`scrollWidth <= 360`) and `>= 44px` touch targets.
- [ ] Rotation defaults form validates `slideDurationSeconds` `[5, 60]` and `commentRotationSeconds` `[3, 20]` without silent clamping and preserves `commentRotationSeconds` when `rotateCommentsWithinSlide` is toggled off.
- [ ] Cocktail override controls enforce mutual exclusion (`Default | Pinned | Excluded`) and provide both drag-and-drop and accessible Move Up / Move Down buttons to set `pinOrder`.
- [ ] Deck Preview fetches strictly `GET /api/v1/promotion/preview` (zero requests to `GET /api/v1/promotion/deck`), renders exact slide order with `thumbUrl` previews, displays a non-scannable QR placeholder graphic (`0` `/enter/qr?t=` tokens in DOM or network traffic), and shows explicit `NOT_MAKEABLE` and `NO_HERO_PHOTO` badges for every `ineligiblePinnedCocktails` entry.
- [ ] Saving sends `expectedUpdatedAt`; on `409 CONFLICT`, unsaved edits are preserved and both `"Reload Latest Settings"` and `"Overwrite with My Changes"` (atomic last-write-wins) function cleanly.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Co-Host browser also holds a paired `hb_display` cookie | `isPromotionRoute: false` resolves `COHOST_BROWSER`; settings and preview load and save normally (`REV-009 [G1]`). |
| Co-Host pins a Cocktail that is out of stock and has `0` photos | Save succeeds (`200 OK`); Cocktail appears in `"Ineligible Pinned Cocktails"` with both `NOT_MAKEABLE` and `NO_HERO_PHOTO` badges and is omitted from `preview.slides`. |
| Another Co-Host or `write`+ `API Client` updates settings concurrently | `PUT` returns `409 CONFLICT` (`currentUpdatedAt`); UI keeps draft edits and offers `"Reload Latest Settings"` or `"Overwrite with My Changes"`. |
| Co-Host enters `slideDurationSeconds = 3` or `commentRotationSeconds = 25` | Inline validation error displayed (`5–60` / `3–20`) without clamping; server `422` field errors map cleanly if bypassed. |
| `0` eligible Cocktails exist in the bar | Preview renders the 0-slide Standby Welcome preview with non-scannable QR placeholder and `"0 eligible slides"` badge. |
| PostgreSQL temporarily unavailable (`503 SERVICE_UNAVAILABLE`) on save | Unsaved form edits remain intact; non-destructive retryable error banner allows immediate retry. |
| Co-Host session expires while editing (`401 COHOST_SESSION_EXPIRED`) | Displays re-authentication banner pointing to `/auth/google/start?returnTo=/admin/promotion`. |
| Importing promotion bounds into client components *(routed from `STR-030` review `SEC-N1`)* | Do not import the shared bounds constants directly from `src/db/schema/promotion.ts` into `"use client"` components; pass them as props from the server component or move them to a schema-free constants module. |

## Verification

- Verified by `VER-006` (`home-bar-app:tests/promotion/admin-promotion-ui.e2e.spec.ts`, Cases `T24`–`T25`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npx playwright test --project=mobile-360 tests/promotion/admin-promotion-ui.e2e.spec.ts` in `home-bar-app`.
