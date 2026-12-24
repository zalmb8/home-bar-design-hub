---
id: STR-029
type: str
title: "Build Cocktail Review Form and Co-Host Moderation Dashboard UI"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-005]
  implements: [CMP-003, CTR-005]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# STR-029: Build Cocktail Review Form and Co-Host Moderation Dashboard UI

## Goal

Build the folded, `360px`+ mobile-first React Server Component + selectively hydrated client UI surfaces owned by `CMP-003`: the Cocktail Review Section & half-star Review Form (integrated into `home-bar-app:src/app/(catalog)/cocktails/[cocktailId]/page.tsx`) and the `COHOST_BROWSER`-only Co-Host Moderation Dashboard (`home-bar-app:src/app/(admin)/admin/moderation/page.tsx`) supporting Reviews Queue management, Retained Hides (`DeletedWithRetainedHide`) inspection and single-Cocktail clearance, and the explicit two-step Guest Removal workflow (`CTR-005` → `CTR-002`), with strict XSS plain-text escaping and zero email or raw Google avatar URL exposure.

## Scope

**In Scope:**

- Co-located client/shared review UI components under `home-bar-app:src/components/reviews/`:
  - `ReviewerAvatar.tsx` — renders gated `/api/v1/media/avatars/{userId}/{avatarHash16}` with automatic deterministic accessible initials fallback badge when `avatarUrl === null` or image load fails (`404`/`5xx`), zero external `googleusercontent.com` URLs.
  - `ReviewForm.tsx` — `360px`-safe half-star rating selector (`1.0–5.0` in `0.5` increments), bounded plain-text comment `<textarea>` with live `\r\n`-normalized Unicode code-point counter (`0 / 1000`), visible Promotion Mode featuring notice (`>= 4.0` stars), prefilled edit mode (`PUT .../reviews/me`), and confirmed self-delete (`DELETE .../reviews/me`).
  - `CocktailReviewsSection.tsx` — Aggregate Rating badge (`4.3 ★ (12)` or `"Be the first to rate!"`), sort selector + paginated `visible` Reviews list (`GET .../reviews`), Google Sign-In CTA (`/auth/google/start?returnTo=/cocktails/{cocktailId}`) for anonymous `GUEST_PASS` / stale-`hb_identity` viewers, and `<ReviewForm />` for `BAR_GUEST_AUTH_UNLOCKED` and `COHOST_BROWSER` viewers (working identically on Makeable and un-Makeable Cocktails).
  - `ModerationDashboard.tsx` — Co-Host interactive dashboard with **Reviews Queue** tab (visibility/cocktail/author/sort filters, Soft-Hide with optional `<= 250`-code-point reason, Re-Hide reason edit/clear, Un-Hide, confirmed Hard-Delete), **Retained Hides** tab (`orphanedOnly` filter surfacing `DeletedWithRetainedHide` tombstones + single-Cocktail **Clear Retained Hide** action), and explicit two-step **Remove Guest Reviews & Profile** modal workflow (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` followed conditionally by `CTR-002` `DELETE /api/v1/users/{userId}?confirm=true` when `profilePurgeEligible === true`).
- Sole owner of wiring `<CocktailReviewsSection />` into `home-bar-app:src/app/(catalog)/cocktails/[cocktailId]/page.tsx`, replacing `STR-023`'s `<CocktailReviewsSlot />`, hydrated server-side via `listVisibleReviews(cocktailId, ...)` (`STR-026`, avoiding an extra initial HTTP round-trip per `NFR-002`).
- Co-Host Moderation Dashboard Server Component page `home-bar-app:src/app/(admin)/admin/moderation/page.tsx` guarded server-side strictly for `COHOST_BROWSER`.

**Out of Scope:**

- Base Cocktail detail recipe, photo gallery, Makeable status banner, and Catalog Viewer browsing UI (`EPC-004` / `STR-023`, which owns the outer `cocktails/[cocktailId]/page.tsx` layout; `STR-029` integrates cleanly into its Reviews section slot).
- Global app shell (`src/app/layout.tsx`, owned by `EPC-001`) and Access/Displays/Tokens/Export/Promotion admin pages (`EPC-002`, `EPC-003`, `EPC-006`).
- Any display of guest or Co-Host email addresses, `hidden_by_api_token_id`, or raw Google profile picture URLs (`NFR-001`, `ADR-003`).

## Target Files / Modules

- `home-bar-app:src/components/reviews/ReviewerAvatar.tsx` — Gated avatar `<img>` with deterministic accessible initials fallback badge.
- `home-bar-app:src/components/reviews/ReviewForm.tsx` — Half-star (`1.0–5.0` in `0.5` steps) rating & live `1000`-code-point comment form, Promotion Mode notice, prefilled edit, and confirmed self-delete.
- `home-bar-app:src/components/reviews/CocktailReviewsSection.tsx` — Aggregate Rating header, Google Sign-In CTA vs. Review Form branching, sort/pagination controls, and escaped plain-text visible Review cards.
- `home-bar-app:src/components/reviews/ModerationDashboard.tsx` — Reviews Queue tab, Retained Hides (`DeletedWithRetainedHide`) tab, inline soft-hide/un-hide/clear-hide/hard-delete modals, and two-step Guest Removal modal flow.
- `home-bar-app:src/app/(catalog)/cocktails/[cocktailId]/page.tsx` — Wires server-side `listVisibleReviews` initial data and `<CocktailReviewsSection />` into the Cocktail detail page in place of `<CocktailReviewsSlot />`.
- `home-bar-app:src/app/(admin)/admin/moderation/page.tsx` — `COHOST_BROWSER`-guarded Server Component rendering `<ModerationDashboard />`.

## Implementation Details

1. **Mobile-First `360px`+, Zero-XSS & Zero-PII Baseline (`NFR-001`, `NFR-002`, `ADR-003`):**
   - Style all views with Tailwind CSS mobile-first layouts (`document.documentElement.scrollWidth <= 360` at `360px` viewport width; `>= 44px` minimum tap targets on half-star controls, tabs, filter buttons, and moderation actions; stacked card layouts on mobile transitioning to roomy layouts on `md:`+).
   - Render every Review `comment`, `displayName`, `cocktailName`, and moderation `reason` strictly as React-escaped text nodes (`whitespace-pre-wrap break-words`; **NEVER** `dangerouslySetInnerHTML`), guaranteeing `0` XSS execution (`FLW-002`).
   - `ReviewerAvatar.tsx`: when `avatarUrl` is non-null (`/api/v1/media/avatars/{userId}/{avatarHash16}`), render `<img src={avatarUrl} alt="" loading="lazy" decoding="async" onError={() => setFailed(true)} />`; when `avatarUrl === null` or `failed === true`, render a deterministic, accessible initials badge derived from `displayName` (`aria-hidden="true"` alongside visible `displayName`). Never reference `googleusercontent.com` URLs or email addresses.
2. **Cocktail Detail Review Section (`src/app/(catalog)/cocktails/[cocktailId]/page.tsx` + `CocktailReviewsSection.tsx` + `ReviewForm.tsx`, `FLW-002`, `CMP-003`):**
   - **SSR Initial Hydration (`NFR-002`):** `cocktails/[cocktailId]/page.tsx` (already gated by `authenticatePage` in `STR-023`, whose `auth` it reuses) loads `const initialReviewsPage = await listVisibleReviews(cocktailId, { limit: 50, offset: 0, sort: "-updatedAt", viewerUserId: auth.userProfileId ?? null })` (`STR-026`) and renders `<CocktailReviewsSection initialReviewsPage={initialReviewsPage} viewerMode={viewerMode} />`, where `viewerMode: "guest_pass" | "authenticated"` (`authenticated` covers `BAR_GUEST_AUTH_UNLOCKED` and `COHOST_BROWSER`). The section reads `cocktailId` from `initialReviewsPage.cocktailId`. Works identically whether the Cocktail is Makeable or un-Makeable.
   - **Aggregate Rating Badge:** Displays `${aggregate.averageRating.toFixed(1)} ★ (${aggregate.reviewCount})` (e.g., `4.3 ★ (12)`) when `aggregate.reviewCount > 0`, or `"Be the first to rate!"` when `aggregate.reviewCount === 0`.
   - **Anonymous `GUEST_PASS` / Stale-`hb_identity` CTA:** When `viewerMode === "guest_pass"` (or after `PUT`/`DELETE .../reviews/me` returns `401 GOOGLE_AUTH_REQUIRED`), render a touch-friendly link button `"Sign in with Google to rate & review"` targeting `/auth/google/start?returnTo=/cocktails/{cocktailId}` (URL-encoded `returnTo` query parameter matching `STR-008`).
   - **Authenticated Review Form (`ReviewForm.tsx`):**
     - **Half-Star Selector:** `9` discrete `0.5`-star values (`1.0`, `1.5`, `2.0`, `2.5`, `3.0`, `3.5`, `4.0`, `4.5`, `5.0`) implemented as an accessible radio group (`role="radiogroup"`) with `>= 44px` tap targets and clear selected value readout (e.g., `"4.5 out of 5 stars"`), fitting cleanly within `360px` width without horizontal scroll.
     - **Comment Textarea & Live Code-Point Counter:** Optional plain-text `<textarea>` computing live length via `Array.from(value.replace(/\r\n/g, "\n").replace(/\r/g, "\n").replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/g, "").trim().normalize("NFC")).length` (skipping `.normalize("NFC")` past `max * 8` UTF-16 units to prevent combining-mark freezes, matching `STR-027`'s server normalization and `CTR-005`, updated per `STR-029` review `COR-N1`) and displaying `${count} / 1000` with clear error styling when `count > 1000`.
     - **Visible Promotion Mode Featuring Notice (`FLW-002`, `REV-002 [S3]`):** Always rendered inside the form above the submit button: *"Comments rated 4.0 stars or higher may be displayed with your Google display name and profile photo on the bar's room-visible Promotion Mode screen. Household Co-Hosts may hide any Review."*
     - **Prefill, Upsert & Self-Delete:** When `viewerReview !== null`, prefill `rating` and `comment`, label primary button `"Update Review"` (vs. `"Submit Review"`), call `PUT /api/v1/cocktails/${cocktailId}/reviews/me` (`credentials: "same-origin"`, `Content-Type: application/json`), update `aggregate`, `viewerReview`, and refresh visible items immediately on `200`/`201`. Provide a `"Delete My Review"` button behind an inline confirmation step calling `DELETE /api/v1/cocktails/${cocktailId}/reviews/me`, clearing the form and updating `aggregate` on `200 OK`. Never render internal moderation `reason` (not present on `viewerReview`).
   - **Visible Reviews List:** Renders each `VisibleReviewItem` (`ReviewerAvatar`, `displayName`, star rating, escaped plain-text comment, formatted timestamp), sort dropdown (`Newest`, `Oldest`, `Highest Rated`, `Lowest Rated` → `-updatedAt`, `updatedAt`, `-rating`, `rating`), and `"Load more"` pagination button (shown while `hasMore`) fetching `GET /api/v1/cocktails/${cocktailId}/reviews?limit=50&offset=${items.length}&sort=...`; the next offset is always derived from the rows already loaded, and changing `sort` reloads from `offset=0`.
3. **Co-Host Moderation Dashboard (`src/app/(admin)/admin/moderation/page.tsx` + `ModerationDashboard.tsx`, `FLW-004`, `CMP-003`):**
   - **Server-Side Guard:** `page.tsx` calls `STR-009` `authenticatePage` with `{ allowedPrincipals: ["COHOST_BROWSER"], isCoHostOnly: true, isPromotionRoute: false, isCheckIn: false, failureMode: "html_gate_redirect" } satisfies RoutePolicy`, redirecting unauthenticated callers (`307`/`303`) to `/gate` and unlocked Bar Guests (`403`) to `/` with zero moderation data rendered. Server Components never emit `Set-Cookie`.
   - **Tab 1 — Reviews Queue (`GET /api/v1/moderation/reviews`):**
     - Controls: `visibility` filter (`All`, `Visible`, `Hidden`), optional `cocktailId` / `authorId` filter badges (clickable from any card to pivot), and `sort` (`-updatedAt`, `-createdAt`, `-rating`, `rating`).
     - Each card displays Cocktail name (link to `/cocktails/${cocktailId}`), `ReviewerAvatar` + `author.displayName`, star rating, escaped plain-text comment, `Visible` / `Hidden` pill, and when hidden: `moderation.hiddenAt`, `moderation.hiddenByActorType` (`"Co-Host"` or `"API Token"`), and escaped `moderation.reason` (or `"No reason recorded"`).
     - **Inline Moderation Controls (clear distinction between Soft-Hide and Hard-Delete):**
       - **Soft-Hide / Update Hide Reason:** Opens inline/modal form with optional `<= 250`-code-point `reason` textarea (`0 / 250` live counter) explaining *"Soft-hiding excludes this Review from guests, Aggregate Ratings, and Promotion Mode. The hide stays active even if the author edits or self-deletes and resubmits."* Calls `POST /api/v1/reviews/${reviewId}/hide` (omitting `reason` when unchanged on re-hide, passing `null` when explicitly cleared, or passing normalized text when updated).
       - **Un-Hide:** Calls `POST /api/v1/reviews/${reviewId}/unhide`, restoring visibility and clearing the retained hide.
       - **Hard-Delete:** Opens explicit confirmation dialog explaining *"Permanently deletes this Review AND clears any retained hide so this guest can submit a fresh, visible Review later."* Calls `DELETE /api/v1/reviews/${reviewId}`.
   - **Tab 2 — Retained Hides (`GET /api/v1/moderation/hides`):**
     - Controls: `"Orphaned tombstones only"` checkbox (`orphanedOnly=true`, surfacing `DeletedWithRetainedHide` records where `hasActiveReview === false` and `reviewId === null`), optional `cocktailId` / `authorUserId` filters, and sort (`-hiddenAt`, `hiddenAt`).
     - Each card displays Cocktail name, `authorDisplayName`, `authorUserId`, status pill (`"Author Self-Deleted — Retained Hide"` when `!hasActiveReview` vs. `"Active Hidden Review"`), `hiddenAt`, `hiddenByActorType`, and escaped `reason`.
     - **Clear Retained Hide:** Opens confirmation dialog explaining *"Removes the retained hide for this guest on this Cocktail so they can submit a visible Review (or restores their active hidden Review to visible)."* Calls `DELETE /api/v1/moderation/hides/${hideId}` and refreshes both tabs.
   - **Explicit Two-Step Guest Removal Workflow (`REV-002 [D6]`):**
     - Triggered from any Review card or Retained Hide row via `"Remove Guest Data..."` for `authorUserId` (`authorDisplayName`).
     - **Step 1 Modal:** Summarizes permanent deletion of all Reviews and retained hides for `authorDisplayName` across all Cocktails. Confirming calls `DELETE /api/v1/moderation/users/${userId}/reviews?confirm=true` and displays `{ deletedReviews, deletedHides }`.
     - **Step 2 Conditional Follow-Up:**
       - When `profilePurgeEligible === true`: renders explicit Step-2 confirmation panel `"Step 2: Permanently Purge Guest Profile & Avatar"` explaining that this removes the guest's `UserProfile`, active sessions, and stored avatar copy (excluding them from future exports). Confirming calls `CTR-002` `DELETE /api/v1/users/${userId}?confirm=true` and surfaces `{ purged: true, sessionsRevoked, avatarCleanupEnqueued }` (or handles `409 REFERENCE_CONFLICT` cleanly if the guest concurrently posted a new Review).
       - When `profilePurgeEligible === false` (active allowlisted Co-Host): displays `"All Reviews and retained hides removed. Active Household Co-Host profiles cannot be purged."` and does NOT invoke `DELETE /api/v1/users/{userId}`.

## Acceptance Criteria

- [ ] Both the Cocktail detail Review section (`src/app/(catalog)/cocktails/[cocktailId]/page.tsx`) and Co-Host Moderation Dashboard (`src/app/(admin)/admin/moderation/page.tsx`) render cleanly at `360px` viewport width with zero horizontal scroll (`document.documentElement.scrollWidth <= 360`) and `>= 44px` interactive tap targets.
- [ ] Anonymous `GUEST_PASS` viewers see the Aggregate Rating (`4.3 ★ (12)` or `"Be the first to rate!"`), paginated `visible` Reviews, and the `"Sign in with Google to rate & review"` CTA pointing to `/auth/google/start?returnTo=/cocktails/{cocktailId}` (never an edit form).
- [ ] Authenticated Bar Guests (`BAR_GUEST_AUTH_UNLOCKED`) and Household Co-Hosts see the `0.5`-star selector, live `\r\n`-normalized `1000`-code-point comment counter, and the visible Promotion Mode featuring notice (`>= 4.0` stars), can submit/edit/self-delete Reviews on both Makeable and un-Makeable Cocktails, and see `viewerReview` prefilled on reload.
- [ ] Untrusted Review comments (e.g., `<script>window.__xss=1</script><img src=x onerror=alert(1)>`) render strictly as escaped inert plain text across both the Cocktail page and Moderation Dashboard (`0` script execution), and avatars use strictly `/api/v1/media/avatars/...` with initials fallback on `null`/`404` (`0` `googleusercontent.com` requests, `0` email addresses in DOM/RSC).
- [ ] Co-Host Moderation Dashboard is inaccessible to non-Co-Host browsers, supports Soft-Hide (with reason), Un-Hide, confirmed Hard-Delete, Retained Hides (`orphanedOnly=true` / `DeletedWithRetainedHide`) inspection + single-Cocktail Clear Retained Hide, and executes the explicit two-step Guest Removal workflow (`CTR-005` Step 1 → conditional `CTR-002` Step 2 only when `profilePurgeEligible === true`).

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Guest Pass expires or House Code rotates mid-edit (`401 GUEST_PASS_EXPIRED` / `GUEST_PASS_REVOKED`) | Client navigates cleanly to `/gate` without crashing or losing error clarity. |
| `hb_identity` expires while `hb_guest_pass` stays valid (`401 GOOGLE_AUTH_REQUIRED` on `PUT`/`DELETE .../reviews/me`) | Switches Review Form smoothly to read-only Guest Pass mode showing `"Your Google sign-in expired — sign in again to save your Review"` with `/auth/google/start?returnTo=...` button while keeping visible Reviews readable. |
| Reviewer avatar returns `404` or `503` from `/api/v1/media/avatars/...` | `ReviewerAvatar` `onError` swaps cleanly to the accessible initials badge without broken image icons or blocking page render (`CMP-003` Failure Modes). |
| Cocktail is hard-deleted while guest submits Review (`404 NOT_FOUND`) | Renders non-blocking banner `"This Cocktail is no longer available."` with a link back to `/` (`FLW-002`). |
| Server returns `422 VALIDATION_ERROR` with `details.fields` | Highlights the specific invalid field (`rating`, `comment`, or `reason`) inline without wiping other valid form inputs. |
| Step-2 Guest Purge returns `409 REFERENCE_CONFLICT` (e.g., guest submitted a new Review between Step 1 and Step 2) | Displays clear non-destructive alert showing `{ remainingReviews, retainedHides }` and offers re-running Step 1 before retrying Step 2. |
| Bidi override characters in Review comments *(routed from `STR-027` review `SEC-N2`)* | Plain-text normalization preserves Unicode bidi characters (e.g. `U+202E`); render comments, display names, and moderation reasons as escaped text inside bidi-isolated elements (`<bdi>` or CSS `unicode-bidi: isolate`) so untrusted text cannot visually reorder surrounding UI labels. |

## Verification

- Story prerequisites: `STR-009`, `STR-023`, `STR-026`, `STR-027`, `STR-028`.
- Verified by `VER-005` Playwright cases `T22` (anonymous `GUEST_PASS` CTA, `"Be the first to rate!"`, `360px` zero horizontal scroll, initials avatar fallback), `T23` (authenticated Bar Guest half-star Review submit, live `1000`-code-point counter, visible Promotion Mode notice, XSS escaping, prefilled edit & self-delete on Makeable & un-Makeable Cocktails), and `T24` (Co-Host `/admin/moderation` queue, soft-hide with reason, Retained Hides `DeletedWithRetainedHide` tab + Clear Retained Hide, hard-delete, two-step Guest Removal flow, non-Co-Host access block, and `360px` layout) in `home-bar-app:tests/reviews/reviews-ui.e2e.spec.ts` (`--project=mobile-360`).
