---
id: DOM-005
type: dom
title: "Review and Retained Moderation State"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [CMP-003]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
---

# DOM-005: Review and Retained Moderation State

## Overview

`DOM-005` is the logical data model owned exclusively by `CMP-003` (*Reviews and Moderation*). It represents the **`Review`** aggregate and its companion **`ReviewHide`** retained moderation tombstone for a single `(Cocktail, User Profile)` pair in **Home Bar**.

Modeling soft-hide moderation as a separate **`ReviewHide`** record keyed by `(cocktail_id, author_user_id)`—rather than solely as a boolean column on `Review`—enforces `NFR-001`, `conceptual-domain.md` Rules 3–4, and `REV-002 [B1]`: a **Household Co-Host** (or `admin`-scoped **API Client**) soft-hide persists not only when the author edits their Review in place, but also if the author self-deletes their hidden Review and later submits a new one on the same **Cocktail**. Only an explicit Co-Host/`admin` **un-hide**, **clear retained hide** (`DELETE /api/v1/moderation/hides/{hideId}`), **hard-delete**, or confirmed per-guest bulk removal clears the retained hide (`0` self-unhide bypasses). This model also defines the deterministic **Aggregate Rating** calculation, the **High-Rater Comment** eligibility predicate for **Promotion Mode** (`NFR-003`), the `ON DELETE RESTRICT` foreign-key guard supporting two-step guest data removal (`REV-002 [D6]`), and the normalized allowlisted **Data Portability** projection (`NFR-004`).

## Logical Attributes

### Entity 1: `Review` (`reviews` table)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUID (UUIDv7) | Yes | Immutable primary identifier (`PRIMARY KEY`, opaque URL-safe string per `ADR-004`). |
| `cocktail_id` | UUID | Yes | Foreign key → `cocktails.id` (`DOM-003`) `ON DELETE CASCADE`. Reviews may target any Cocktail (whether currently **Makeable** or un-Makeable). |
| `author_user_id` | UUID | Yes | Foreign key → `user_profiles.id` (`DOM-001`) **`ON DELETE RESTRICT`** (prevents a `UserProfile` purge from silently cascade-wiping Reviews; enforces two-step guest removal per `DOM-001` Invariant 7 and `REV-002 [D6]`). Identifies the Google-authenticated **Bar Guest** (`ACT-002`) or **Household Co-Host** (`ACT-001`); never an `API Token`. |
| `rating_half_stars` | SmallInt (`INT2`) | Yes | `CHECK (rating_half_stars BETWEEN 2 AND 10)`. Exact integer half-star representation of `1.0–5.0` stars in `0.5`-star increments (`2 = 1.0`, `3 = 1.5`, …, `8 = 4.0`, `9 = 4.5`, `10 = 5.0`); eliminates floating-point drift in SQL constraints and aggregations. Logical decimal value `rating = rating_half_stars / 2.0`. |
| `comment` | Text | No | Nullable plain text. Server normalizes `\r\n` and `\r` line endings to `\n` prior to enforcing the `1000`-code-point cap, trims leading/trailing whitespace, applies Unicode NFC normalization, strips ASCII control characters except `\n`, and converts empty/whitespace-only strings to `NULL`. `CHECK (comment IS NULL OR char_length(comment) BETWEEN 1 AND 1000)`. Zero raw HTML; output-escaped on render (`FLW-002`). |
| `visibility` | Enum (`visible`, `hidden`) | Yes | Default `'visible'`. Synchronized transactionally with `review_hides`: `visibility = 'hidden'` if and only if a matching `review_hides` row exists for `(cocktail_id, author_user_id)`. |
| `created_at` | Timestamp (UTC) | Yes | Immutable creation timestamp (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). Resets if an author self-deletes and later creates a new Review. |
| `updated_at` | Timestamp (UTC) | Yes | Last author edit timestamp (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). Updated when the author modifies `rating_half_stars` or `comment`; moderation actions update `review_hides.hidden_at` without mutating author content timestamps. |

**PostgreSQL Constraints & Indexes on `reviews`:**

- `UNIQUE (cocktail_id, author_user_id)` — enforces at most **one** active `Review` per Google user per Cocktail (`NFR-001`, `conceptual-domain.md` Rule 3).
- `CHECK (rating_half_stars BETWEEN 2 AND 10)` — enforces the `1.0–5.0` half-star scale.
- `CHECK (comment IS NULL OR char_length(comment) BETWEEN 1 AND 1000)` — bounds comment length and forbids empty strings.
- `INDEX idx_reviews_cocktail_visible ON reviews (cocktail_id, updated_at DESC, id ASC) WHERE visibility = 'visible'` — accelerates visible Review listing (with deterministic `id ASC` tie-breaker), live **Aggregate Rating** computation, and **High-Rater Comment** projection.
- `INDEX idx_reviews_moderation_queue ON reviews (visibility, updated_at DESC, id ASC)` — accelerates Co-Host / `admin` Moderation Queue filtering and deterministic pagination.
- `INDEX idx_reviews_author ON reviews (author_user_id)` — accelerates per-guest bulk removal (`FLW-004`, `REV-002 [D6]`) and `getUserReviewAndHideCounts`.

### Entity 2: `ReviewHide` (`review_hides` table — Retained Moderation Tombstone)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUID (UUIDv7) | Yes | Immutable primary identifier (`PRIMARY KEY`). |
| `cocktail_id` | UUID | Yes | Foreign key → `cocktails.id` (`DOM-003`) `ON DELETE CASCADE`. |
| `author_user_id` | UUID | Yes | Foreign key → `user_profiles.id` (`DOM-001`) **`ON DELETE RESTRICT`** (guarantees a `UserProfile` purge can never silently cascade-wipe retained moderation hides; enforces `DOM-001` Invariant 7 and `REV-002 [D6]`). |
| `hidden_at` | Timestamp (UTC) | Yes | Timestamp when soft-hide moderation was applied (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). |
| `hidden_by_actor_type` | Enum (`cohost`, `api_token`) | Yes | Audit indicator of whether moderation was invoked via a Co-Host browser session or an `admin`-scoped `API Token`. Preserved in `NFR-004` portable exports for lossless restore. |
| `hidden_by_user_id` | UUID | No | Foreign key → `user_profiles.id` (`DOM-001`) `ON DELETE SET NULL`. Populated when `hidden_by_actor_type = 'cohost'`; `NULL` for `api_token`. |
| `hidden_by_api_token_id` | UUID | No | Foreign key → `api_tokens.id` (`DOM-002`) `ON DELETE SET NULL`. Populated when `hidden_by_actor_type = 'api_token'`; `NULL` for `cohost`. Strictly excluded from `NFR-004` portable exports. |
| `reason` | Text | No | Optional internal moderation note. Server normalizes `\r\n` and `\r` to `\n`, trims leading/trailing whitespace, applies Unicode NFC normalization, strips ASCII control characters except `\n` (consistently with `comment`), and converts empty/whitespace-only strings to `NULL` prior to enforcing `CHECK (reason IS NULL OR char_length(reason) BETWEEN 1 AND 250)`. Visible exclusively to Co-Hosts and `admin` API Clients; never exposed to Bar Guests or Promotion Mode. |

**PostgreSQL Constraints & Indexes on `review_hides`:**

- `UNIQUE (cocktail_id, author_user_id)` — enforces at most one retained soft-hide record per `(author, Cocktail)` pair; survives author self-deletion of `reviews`.
- `CHECK ((hidden_by_actor_type = 'cohost' AND hidden_by_api_token_id IS NULL) OR (hidden_by_actor_type = 'api_token' AND hidden_by_user_id IS NULL))` — enforces consistent moderator attribution.
- `INDEX idx_review_hides_author ON review_hides (author_user_id)` — accelerates per-guest removal cleanup, `getUserReviewAndHideCounts`, and `authorUserId` filtering.
- `INDEX idx_review_hides_hidden_at ON review_hides (hidden_at DESC, id ASC)` — accelerates paginated `GET /api/v1/moderation/hides` inspection of active and orphaned (`DeletedWithRetainedHide`) moderation tombstones.

### Derived Read Projections (Non-Persisted, Computed Live)

| Projection | Formula / Predicate | Output Shape |
| :--- | :--- | :--- |
| **Aggregate Rating** | Computed over `reviews` rows for `cocktail_id` where `visibility = 'visible'`. Co-Host Reviews count identically to Bar Guest Reviews; zero minimum review count applies. When `visibleReviewCount = 0`, `averageRating = null` and `reviewCount = 0` (UI renders `"Be the first to rate!"`). When `visibleReviewCount >= 1`, arithmetic mean rounded half-up to 1 decimal place: PostgreSQL `ROUND(AVG(rating_half_stars::numeric / 2.0), 1)`. | `{ averageRating: number \| null, reviewCount: integer }` |
| **High-Rater Comment** | `visibility = 'visible' AND rating_half_stars >= 8 AND comment IS NOT NULL AND char_length(btrim(comment)) > 0` (i.e., `visible`, `rating >= 4.0`, non-empty trimmed comment). Includes both Bar Guest and Household Co-Host Reviews. Ordered deterministically by `rating_half_stars DESC, updated_at DESC, id ASC` (logically `rating DESC, updatedAt DESC, reviewId ASC`) for stable Promotion Deck `ETag` hashing (`ADR-004`). Includes `createdAt` for display rendering alongside `updatedAt` for strong `ETag` invalidation on edits; `authorAvatarUrl` is `/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`. | `{ reviewId, cocktailId, rating, comment, authorDisplayName, authorAvatarUrl, createdAt, updatedAt }` |

## Relationships & Cardinality

- `Cocktail` (`DOM-003`) **1 : N** `Review` (`DOM-005`) and **1 : N** `ReviewHide` (`DOM-005`) — Each Review and ReviewHide targets exactly one Cocktail. Hard-deleting a Cocktail (`FLW-001`, `FLW-005`) cascades (`ON DELETE CASCADE`) to permanently remove all of its `reviews` and `review_hides`.
- `UserProfile` (`DOM-001`) **1 : N** `Review` (`DOM-005`) and **1 : N** `ReviewHide` (`DOM-005`) — Each Review is authored by exactly one Google-authenticated User Profile (Bar Guest or Household Co-Host); `API Clients` cannot author Reviews (`NFR-001`). Both `reviews.author_user_id` and `review_hides.author_user_id` enforce **`ON DELETE RESTRICT`** so a `UserProfile` cannot be purged while any Review or retained moderation hide remains (`DOM-001` Invariant 7, `REV-002 [D6]`). Reviewer `displayName` and Home Bar-held avatar path (`/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`) are resolved by joining `user_profiles` at read time (never duplicating `verified_email` into `DOM-005`).
- `(Cocktail, UserProfile)` **1 : 0..1** `Review` — At most one active Review exists per user per Cocktail (`UNIQUE (cocktail_id, author_user_id)`).
- `(Cocktail, UserProfile)` **1 : 0..1** `ReviewHide` — At most one retained soft-hide moderation record exists per user per Cocktail (`UNIQUE (cocktail_id, author_user_id)`), independent of whether a `Review` row currently exists.

## Business Invariants

1. **Single Active Review per User per Cocktail:** For any `(cocktail_id, author_user_id)` pair, at most one row may exist in `reviews` (`NFR-001`, `conceptual-domain.md` Rule 3). Subsequent submissions from the same author upsert in place rather than inserting duplicates.
2. **Visibility–Tombstone Biconditional:** Within every committed database state, for any existing `Review` row `r`, `r.visibility = 'hidden'` **if and only if** a `ReviewHide` row exists for `(r.cocktail_id, r.author_user_id)`. All mutations touching `reviews` or `review_hides` execute inside a single ACID PostgreSQL transaction locking the `(cocktail_id, author_user_id)` pair to eliminate race conditions between simultaneous author upserts and Co-Host moderation.
3. **Zero Self-Unhide Bypasses (`REV-002 [B1]`, `NFR-001`):**
   - Editing an existing `hidden` Review updates `rating_half_stars`, `comment`, and `updated_at` in place while keeping `visibility = 'hidden'` and preserving the `review_hides` row.
   - Author self-deletion (`DELETE .../reviews/me`) permanently deletes the `reviews` row (removing rating and comment) but **never** deletes a matching `review_hides` row.
   - Submitting a new Review when a `review_hides` row already exists for `(cocktail_id, author_user_id)` inserts the new `reviews` row directly with `visibility = 'hidden'`.
   - Only a Co-Host (or `admin` API Client) **un-hide**, **clear retained hide** (`clearRetainedHide()`), **hard-delete**, confirmed per-guest bulk removal, or Cocktail cascade delete removes a `review_hides` row.
4. **Hard-Delete & Retained-Hide Clearance:** A Co-Host or `admin` API Client hard-delete (`DELETE /api/v1/reviews/{reviewId}`) permanently removes both the `reviews` row and any matching `review_hides` row for `(cocktail_id, author_user_id)`, allowing that user to submit a fresh, `visible` Review later (`conceptual-domain.md` Rule 4). Independently, `clearRetainedHide()` (`DELETE /api/v1/moderation/hides/{hideId}`) clears a retained `review_hides` record at single-Cocktail granularity even after author self-deletion (`DeletedWithRetainedHide -> NoReview`), or restores a `Hidden` Review to `Visible` when an active Review exists (equivalent to `moderateUnhide()`).
5. **Two-Step Guest Removal & `ON DELETE RESTRICT` Guard (`REV-002 [D6]`):** `bulkRemoveUserReviews()` (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`) deletes all `reviews` and `review_hides` for `author_user_id` without deleting `user_profiles`. Purging the guest's `UserProfile` is strictly step 2 via `CTR-002` (`DELETE /api/v1/users/{userId}?confirm=true`, when `profilePurgeEligible === true`), which checks `remainingReviews === 0 && retainedHides === 0` via `CTR-005`'s `getUserReviewAndHideCounts(txOrDb, userId)` and is additionally enforced by PostgreSQL `ON DELETE RESTRICT` on both `author_user_id` foreign keys.
6. **Makeable Independence:** Reviews may be created, updated, self-deleted, and moderated on any existing Cocktail regardless of whether that Cocktail is currently **Makeable** or un-Makeable (`conceptual-domain.md` Rule 3, `FLW-002`).
7. **Aggregate Rating Exclusion & Determinism:** `hidden` Reviews are strictly excluded from `averageRating` and `reviewCount`. Co-Host Reviews are weighted identically to Bar Guest Reviews, no minimum review count applies, and rounding is strictly half-up to 1 decimal place (`ROUND(AVG(rating_half_stars::numeric / 2.0), 1)`). Zero `visible` Reviews yield `averageRating: null` and `reviewCount: 0`.
8. **High-Rater Comment Eligibility:** Only `visible` Reviews with `rating_half_stars >= 8` (`>= 4.0` stars) and non-empty trimmed `comment` text are eligible for Promotion Mode (`conceptual-domain.md` Rule 5). Any hide, hard-delete, self-delete, rating drop below `4.0`, or comment removal immediately removes the comment from the live projection (propagating to paired displays within `<= 60s` per `NFR-003`).
9. **Zero Email Leakage:** `DOM-005` never stores email addresses or OAuth tokens. Read projections expose only `authorUserId` (where applicable), `displayName`, and the Home Bar-held gated avatar path or `null` (`NFR-001`).
10. **Portable Backup Fidelity (`NFR-004`, `ADR-001`):** `DOM-005` contributes normalized, allowlisted collections to `CMP-005`'s `data.json` portable backup via `CTR-005`'s `getReviewsExportProjection()`—`reviews[]` (`id`, `cocktailId`, `authorUserId`, `rating`, `comment`, `visibility`, `createdAt`, `updatedAt`) and `reviewHides[]` (`id`, `cocktailId`, `authorUserId`, `hiddenAt`, `hiddenByActorType`, `hiddenByUserId`, `reason`)—paired with `userProfiles[]` (`id`, `googleSub`, `displayName`, `avatarHash16`) from `CMP-001` (`DOM-001`). This projection strictly omits `verified_email`, OAuth tokens, and `hidden_by_api_token_id`, while preserving `hiddenByActorType` (`'cohost' | 'api_token'`) and `DeletedWithRetainedHide` tombstones (rows with no active `Review`) for lossless backup and restore. Exports are private backups carrying reviewer display names and Home Bar-held avatar copies and must be stored with the same care as live data (`NFR-004`).

## State Machine

The state machine models the combined `(Review presence, ReviewHide presence)` lifecycle for a single `(cocktail_id, author_user_id)` pair:

```mermaid
stateDiagram-v2
    [*] --> NoReview : cocktailAndProfileExist
    NoReview --> Visible : authorUpsert()
    NoReview --> NoReview : bulkRemoveUserReviews()
    Visible --> Visible : authorUpsert()
    Visible --> Visible : moderateUnhide()
    Visible --> NoReview : authorSelfDelete()
    Visible --> Hidden : moderateHide()
    Visible --> NoReview : moderateHardDelete()
    Visible --> NoReview : bulkRemoveUserReviews()
    Hidden --> Hidden : authorUpsert()
    Hidden --> Hidden : moderateHide()
    Hidden --> DeletedWithRetainedHide : authorSelfDelete()
    Hidden --> Visible : moderateUnhide() / clearRetainedHide()
    Hidden --> NoReview : moderateHardDelete()
    Hidden --> NoReview : bulkRemoveUserReviews()
    DeletedWithRetainedHide --> Hidden : authorUpsert()
    DeletedWithRetainedHide --> NoReview : clearRetainedHide()
    DeletedWithRetainedHide --> NoReview : bulkRemoveUserReviews()
    Visible --> [*] : cocktailCascadeDelete()
    Hidden --> [*] : cocktailCascadeDelete()
    DeletedWithRetainedHide --> [*] : cocktailCascadeDelete()
    NoReview --> [*] : cocktailCascadeDelete() / userProfilePurged()
```

## Transition Rules

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `NoReview` | `cocktailAndProfileExist` | Target `Cocktail` (`DOM-003`) and Google-authenticated `UserProfile` (`DOM-001`) exist; neither `reviews` nor `review_hides` has a row for `(cocktail_id, author_user_id)`. |
| `NoReview` | `Visible` | `authorUpsert()` | Caller holds `COHOST_BROWSER` or (`GUEST_PASS` + `hb_identity`), never an `API Token` or `Promotion Display Session`; valid `rating_half_stars` (`2–10`) and optional plain-text `comment` (`<= 1000` code points after `\r\n`/`\r` → `\n` normalization and trimming); no `review_hides` row exists. Inserts `reviews` with `visibility = 'visible'`. |
| `NoReview` | `NoReview` | `bulkRemoveUserReviews()` | Caller holds `COHOST_BROWSER` or `admin` `API Token` with `?confirm=true`; target `UserProfile` exists with `0` Reviews and `0` hides. Idempotent no-op returning `deletedReviews: 0, deletedHides: 0`. |
| `Visible` | `Visible` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; valid `rating_half_stars` and `comment`; no `review_hides` row exists. Updates `rating_half_stars`, `comment`, and `updated_at` in place. |
| `Visible` | `Visible` | `moderateUnhide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`; no `review_hides` row exists. Idempotent no-op keeping `visibility = 'visible'`. |
| `Visible` | `NoReview` | `authorSelfDelete()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; no `review_hides` row exists. Deletes `reviews` row permanently. |
| `Visible` | `Hidden` | `moderateHide()` | Caller holds `COHOST_BROWSER` (per-request allowlist verified) or `admin` `API Token`. Atomically inserts `review_hides` row for `(cocktail_id, author_user_id)` (with normalized `reason` or `NULL`) and sets `reviews.visibility = 'hidden'`. |
| `Visible` | `NoReview` | `moderateHardDelete()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Permanently deletes `reviews` row (no `review_hides` row present). |
| `Hidden` | `Hidden` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Updates `rating_half_stars`, `comment`, and `updated_at` in place while strictly preserving `visibility = 'hidden'` (`NFR-001`). |
| `Hidden` | `Hidden` | `moderateHide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`; `review_hides` row already exists. Idempotent re-hide: omitting `reason` (`{}`) preserves the existing stored `reason`; passing `{ "reason": null }` or `""`/whitespace-only clears `reason` to `NULL`; passing a non-empty normalized string replaces `reason`. |
| `Hidden` | `DeletedWithRetainedHide` | `authorSelfDelete()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Deletes `reviews` row (removing rating and comment) while **retaining** the `review_hides` row (`REV-002 [B1]`). |
| `Hidden` | `Visible` | `moderateUnhide()` / `clearRetainedHide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Atomically deletes `review_hides` row for `(cocktail_id, author_user_id)` and sets `reviews.visibility = 'visible'` (`clearRetainedHide()` on `Hidden` is equivalent to `moderateUnhide()`). |
| `Hidden` | `NoReview` | `moderateHardDelete()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Atomically deletes both the `reviews` row and the `review_hides` row for `(cocktail_id, author_user_id)`, allowing a fresh `visible` Review later. |
| `DeletedWithRetainedHide` | `Hidden` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Inserts new `reviews` row directly with `visibility = 'hidden'` (`REV-002 [B1]`, `NFR-001`). |
| `DeletedWithRetainedHide` | `NoReview` | `clearRetainedHide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token` (`DELETE /api/v1/moderation/hides/{hideId}`). Permanently deletes the orphaned `review_hides` tombstone so the user may submit a fresh `visible` Review on that Cocktail later. |
| `Visible` / `Hidden` / `DeletedWithRetainedHide` | `NoReview` | `bulkRemoveUserReviews()` | Caller (`COHOST_BROWSER` or `admin` `API Token`) executes confirmed step-1 guest Review/hide removal (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`, `FLW-004`, `REV-002 [D6]`). Atomically deletes all `reviews` and `review_hides` rows for `author_user_id` across all Cocktails without touching `user_profiles`. |
| `Visible` / `Hidden` / `DeletedWithRetainedHide` / `NoReview` | `[*]` | `cocktailCascadeDelete()` | Caller (`COHOST_BROWSER` or `admin` `API Token`) hard-deletes parent `Cocktail` (`DOM-003`). `ON DELETE CASCADE` atomically removes all `reviews` and `review_hides` rows for `cocktail_id`. |
| `NoReview` | `[*]` | `userProfilePurged()` | Caller (`COHOST_BROWSER` or `admin` `API Token`) executes step-2 `UserProfile` purge via `CTR-002` (`DELETE /api/v1/users/{userId}?confirm=true`). Permitted only when `isCoHost === false` and `0` `reviews` / `0` `review_hides` rows remain (enforced both by `CTR-005` `getUserReviewAndHideCounts` and PostgreSQL `ON DELETE RESTRICT`). |
