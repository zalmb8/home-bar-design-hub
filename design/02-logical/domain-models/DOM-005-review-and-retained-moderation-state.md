---
id: DOM-005
type: dom
title: "Review and Retained Moderation State"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [CMP-003]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001]
---

# DOM-005: Review and Retained Moderation State

## Overview

`DOM-005` is the logical data model owned exclusively by `CMP-003` (*Reviews and Moderation*). It represents the **`Review`** aggregate and its companion **`ReviewHide`** retained moderation tombstone for a single `(Cocktail, User Profile)` pair in **Home Bar**.

Modeling soft-hide moderation as a separate **`ReviewHide`** record keyed by `(cocktail_id, author_user_id)`—rather than solely as a boolean column on `Review`—enforces `NFR-001`, `conceptual-domain.md` Rules 3–4, and `REV-002 [B1]`: a **Household Co-Host** (or `admin`-scoped **API Client**) soft-hide persists not only when the author edits their Review in place, but also if the author self-deletes their hidden Review and later submits a new one on the same **Cocktail**. Only an explicit Co-Host/`admin` **un-hide** or **hard-delete** clears the retained hide (`0` self-unhide bypasses). This model also defines the deterministic **Aggregate Rating** calculation, the **High-Rater Comment** eligibility predicate for **Promotion Mode** (`NFR-003`), and the allowlisted **Data Portability** projection (`NFR-004`).

## Logical Attributes

### Entity 1: `Review` (`reviews` table)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUID (UUIDv7) | Yes | Immutable primary identifier (`PRIMARY KEY`, opaque URL-safe string per `ADR-004`). |
| `cocktail_id` | UUID | Yes | Foreign key → `cocktails.id` (`DOM-003`) `ON DELETE CASCADE`. Reviews may target any Cocktail (whether currently **Makeable** or un-Makeable). |
| `author_user_id` | UUID | Yes | Foreign key → `user_profiles.id` (`DOM-001`) `ON DELETE CASCADE`. Identifies the Google-authenticated **Bar Guest** (`ACT-002`) or **Household Co-Host** (`ACT-001`); never an `API Token`. |
| `rating_half_stars` | SmallInt (`INT2`) | Yes | `CHECK (rating_half_stars BETWEEN 2 AND 10)`. Exact integer half-star representation of `1.0–5.0` stars in `0.5`-star increments (`2 = 1.0`, `3 = 1.5`, …, `8 = 4.0`, `9 = 4.5`, `10 = 5.0`); eliminates floating-point drift in SQL constraints and aggregations. Logical decimal value `rating = rating_half_stars / 2.0`. |
| `comment` | Text | No | Nullable plain text. Server trims leading/trailing whitespace, applies Unicode NFC normalization, strips ASCII control characters except `\n`, and converts empty/whitespace-only strings to `NULL`. `CHECK (comment IS NULL OR char_length(comment) BETWEEN 1 AND 1000)`. Zero raw HTML; output-escaped on render (`FLW-002`). |
| `visibility` | Enum (`visible`, `hidden`) | Yes | Default `'visible'`. Synchronized transactionally with `review_hides`: `visibility = 'hidden'` if and only if a matching `review_hides` row exists for `(cocktail_id, author_user_id)`. |
| `created_at` | Timestamp (UTC) | Yes | Immutable creation timestamp (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). Resets if an author self-deletes and later creates a new Review. |
| `updated_at` | Timestamp (UTC) | Yes | Last author edit timestamp (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). Updated when the author modifies `rating_half_stars` or `comment`; moderation actions update `review_hides.hidden_at` without mutating author content timestamps. |

**PostgreSQL Constraints & Indexes on `reviews`:**

- `UNIQUE (cocktail_id, author_user_id)` — enforces at most **one** active `Review` per Google user per Cocktail (`NFR-001`, `conceptual-domain.md` Rule 3).
- `CHECK (rating_half_stars BETWEEN 2 AND 10)` — enforces the `1.0–5.0` half-star scale.
- `CHECK (comment IS NULL OR char_length(comment) BETWEEN 1 AND 1000)` — bounds comment length and forbids empty strings.
- `INDEX idx_reviews_cocktail_visible ON reviews (cocktail_id, updated_at DESC) WHERE visibility = 'visible'` — accelerates visible Review listing, live **Aggregate Rating** computation, and **High-Rater Comment** projection.
- `INDEX idx_reviews_moderation_queue ON reviews (visibility, updated_at DESC)` — accelerates Co-Host / `admin` Moderation Queue filtering.
- `INDEX idx_reviews_author ON reviews (author_user_id)` — accelerates per-guest bulk removal (`FLW-004`, `REV-002 [D6]`).

### Entity 2: `ReviewHide` (`review_hides` table — Retained Moderation Tombstone)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUID (UUIDv7) | Yes | Immutable primary identifier (`PRIMARY KEY`). |
| `cocktail_id` | UUID | Yes | Foreign key → `cocktails.id` (`DOM-003`) `ON DELETE CASCADE`. |
| `author_user_id` | UUID | Yes | Foreign key → `user_profiles.id` (`DOM-001`) `ON DELETE CASCADE`. |
| `hidden_at` | Timestamp (UTC) | Yes | Timestamp when soft-hide moderation was applied (`TIMESTAMPTZ NOT NULL DEFAULT NOW()`). |
| `hidden_by_actor_type` | Enum (`cohost`, `api_token`) | Yes | Audit indicator of whether moderation was invoked via a Co-Host browser session or an `admin`-scoped `API Token`. |
| `hidden_by_user_id` | UUID | No | Foreign key → `user_profiles.id` (`DOM-001`) `ON DELETE SET NULL`. Populated when `hidden_by_actor_type = 'cohost'`; `NULL` for `api_token`. |
| `hidden_by_api_token_id` | UUID | No | Foreign key → `api_tokens.id` (`DOM-002`) `ON DELETE SET NULL`. Populated when `hidden_by_actor_type = 'api_token'`; `NULL` for `cohost`. Strictly excluded from `NFR-004` portable exports. |
| `reason` | Text | No | Optional internal moderation note (`CHECK (reason IS NULL OR char_length(reason) BETWEEN 1 AND 250)`). Visible exclusively to Co-Hosts and `admin` API Clients; never exposed to Bar Guests or Promotion Mode. |

**PostgreSQL Constraints & Indexes on `review_hides`:**

- `UNIQUE (cocktail_id, author_user_id)` — enforces at most one retained soft-hide record per `(author, Cocktail)` pair; survives author self-deletion of `reviews`.
- `CHECK ((hidden_by_actor_type = 'cohost' AND hidden_by_api_token_id IS NULL) OR (hidden_by_actor_type = 'api_token' AND hidden_by_user_id IS NULL))` — enforces consistent moderator attribution.
- `INDEX idx_review_hides_author ON review_hides (author_user_id)` — accelerates per-guest removal cleanup.

### Derived Read Projections (Non-Persisted, Computed Live)

| Projection | Formula / Predicate | Output Shape |
| :--- | :--- | :--- |
| **Aggregate Rating** | Computed over `reviews` rows for `cocktail_id` where `visibility = 'visible'`. Co-Host Reviews count identically to Bar Guest Reviews; zero minimum review count applies. When `visibleReviewCount = 0`, `averageRating = null` and `reviewCount = 0` (UI renders `"Be the first to rate!"`). When `visibleReviewCount >= 1`, arithmetic mean rounded half-up to 1 decimal place: PostgreSQL `ROUND(AVG(rating_half_stars::numeric / 2.0), 1)`. | `{ averageRating: number \| null, reviewCount: integer }` |
| **High-Rater Comment** | `visibility = 'visible' AND rating_half_stars >= 8 AND comment IS NOT NULL AND char_length(btrim(comment)) > 0` (i.e., `visible`, `rating >= 4.0`, non-empty trimmed comment). Includes both Bar Guest and Household Co-Host Reviews. Ordered deterministically by `rating_half_stars DESC, updated_at DESC, id ASC` for stable Promotion Deck `ETag` hashing (`ADR-004`). | `{ reviewId, rating, comment, author: { userId, displayName, avatarUrl }, updatedAt }` |

## Relationships & Cardinality

- `Cocktail` (`DOM-003`) **1 : N** `Review` (`DOM-005`) — Each Review rates exactly one Cocktail. Hard-deleting a Cocktail (`FLW-001`, `FLW-005`) cascades (`ON DELETE CASCADE`) to permanently remove all of its `reviews` and `review_hides`.
- `UserProfile` (`DOM-001`) **1 : N** `Review` (`DOM-005`) — Each Review is authored by exactly one Google-authenticated User Profile (Bar Guest or Household Co-Host); `API Clients` cannot author Reviews (`NFR-001`). Reviewer `displayName` and Home Bar-held avatar path (`/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`) are resolved by joining `user_profiles` at read time (never duplicating `verified_email` into `DOM-005`).
- `(Cocktail, UserProfile)` **1 : 0..1** `Review` — At most one active Review exists per user per Cocktail (`UNIQUE (cocktail_id, author_user_id)`).
- `(Cocktail, UserProfile)` **1 : 0..1** `ReviewHide` — At most one retained soft-hide moderation record exists per user per Cocktail (`UNIQUE (cocktail_id, author_user_id)`), independent of whether a `Review` row currently exists.

## Business Invariants

1. **Single Active Review per User per Cocktail:** For any `(cocktail_id, author_user_id)` pair, at most one row may exist in `reviews` (`NFR-001`, `conceptual-domain.md` Rule 3). Subsequent submissions from the same author upsert in place rather than inserting duplicates.
2. **Visibility–Tombstone Biconditional:** Within every committed database state, for any existing `Review` row `r`, `r.visibility = 'hidden'` **if and only if** a `ReviewHide` row exists for `(r.cocktail_id, r.author_user_id)`. All mutations touching `reviews` or `review_hides` execute inside a single ACID PostgreSQL transaction locking the `(cocktail_id, author_user_id)` pair to eliminate race conditions between simultaneous author upserts and Co-Host moderation.
3. **Zero Self-Unhide Bypasses (`REV-002 [B1]`, `NFR-001`):**
   - Editing an existing `hidden` Review updates `rating_half_stars`, `comment`, and `updated_at` in place while keeping `visibility = 'hidden'` and preserving the `review_hides` row.
   - Author self-deletion (`DELETE .../reviews/me`) permanently deletes the `reviews` row (removing rating and comment) but **never** deletes a matching `review_hides` row.
   - Submitting a new Review when a `review_hides` row already exists for `(cocktail_id, author_user_id)` inserts the new `reviews` row directly with `visibility = 'hidden'`.
   - Only a Co-Host (or `admin` API Client) **un-hide** or **hard-delete** (or bulk guest removal / Cocktail cascade delete) removes a `review_hides` row.
4. **Hard-Delete Clears Moderation History:** A Co-Host or `admin` API Client hard-delete of a Review permanently removes both the `reviews` row and any matching `review_hides` row for `(cocktail_id, author_user_id)`, allowing that user to submit a fresh, `visible` Review later (`conceptual-domain.md` Rule 4).
5. **Makeable Independence:** Reviews may be created, updated, self-deleted, and moderated on any existing Cocktail regardless of whether that Cocktail is currently **Makeable** or un-Makeable (`conceptual-domain.md` Rule 3, `FLW-002`).
6. **Aggregate Rating Exclusion & Determinism:** `hidden` Reviews are strictly excluded from `averageRating` and `reviewCount`. Co-Host Reviews are weighted identically to Bar Guest Reviews, no minimum review count applies, and rounding is strictly half-up to 1 decimal place (`ROUND(AVG(rating_half_stars::numeric / 2.0), 1)`). Zero `visible` Reviews yield `averageRating: null` and `reviewCount: 0`.
7. **High-Rater Comment Eligibility:** Only `visible` Reviews with `rating_half_stars >= 8` (`>= 4.0` stars) and non-empty trimmed `comment` text are eligible for Promotion Mode (`conceptual-domain.md` Rule 5). Any hide, hard-delete, self-delete, rating drop below `4.0`, or comment removal immediately removes the comment from the live projection (propagating to paired displays within `<= 60s` per `NFR-003`).
8. **Zero Email Leakage:** `DOM-005` never stores email addresses or OAuth tokens. Read projections expose only `author_user_id`, `displayName`, and the Home Bar-held gated avatar path or `null` (`NFR-001`).
9. **Portable Backup Fidelity (`NFR-004`, `ADR-001`):** Both `reviews` and `review_hides` are included in the allowlisted `data.json` portable backup projection (`reviews` with `id`, `cocktailId`, `authorUserId`, `authorDisplayName`, `authorAvatarPath`, `rating`, `comment`, `visibility`, `createdAt`, `updatedAt`; `reviewHides` with `id`, `cocktailId`, `authorUserId`, `hiddenAt`, `reason`), strictly omitting `verified_email`, OAuth tokens, and `hidden_by_api_token_id`. Including `review_hides` (including `DeletedWithRetainedHide` tombstones with no active `Review` row) guarantees retained soft-hides survive backup and restore. Exports are private backups carrying reviewer display names and Home Bar-held avatar paths and must be stored with the same care as live data (`NFR-004`).

## State Machine

The state machine models the combined `(Review presence, ReviewHide presence)` lifecycle for a single `(cocktail_id, author_user_id)` pair:

```mermaid
stateDiagram-v2
    [*] --> NoReview : cocktailAndProfileExist
    NoReview --> Visible : authorUpsert()
    Visible --> Visible : authorUpsert()
    Visible --> Visible : moderateUnhide()
    Visible --> NoReview : authorSelfDelete()
    Visible --> Hidden : moderateHide()
    Visible --> NoReview : moderateHardDelete()
    Hidden --> Hidden : authorUpsert()
    Hidden --> Hidden : moderateHide()
    Hidden --> DeletedWithRetainedHide : authorSelfDelete()
    Hidden --> Visible : moderateUnhide()
    Hidden --> NoReview : moderateHardDelete()
    DeletedWithRetainedHide --> Hidden : authorUpsert()
    Visible --> [*] : cocktailCascadeDelete() / bulkRemoveUserReviews()
    Hidden --> [*] : cocktailCascadeDelete() / bulkRemoveUserReviews()
    DeletedWithRetainedHide --> [*] : cocktailCascadeDelete() / bulkRemoveUserReviews()
    NoReview --> [*] : cocktailCascadeDelete()
```

## Transition Rules

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `NoReview` | `cocktailAndProfileExist` | Target `Cocktail` (`DOM-003`) and Google-authenticated `UserProfile` (`DOM-001`) exist; neither `reviews` nor `review_hides` has a row for `(cocktail_id, author_user_id)`. |
| `NoReview` | `Visible` | `authorUpsert()` | Caller holds `COHOST_BROWSER` or (`GUEST_PASS` + `hb_identity`), never an `API Token` or `Promotion Display Session`; valid `rating_half_stars` (`2–10`) and optional plain-text `comment` (`<= 1000` chars); no `review_hides` row exists. Inserts `reviews` with `visibility = 'visible'`. |
| `Visible` | `Visible` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; valid `rating_half_stars` and `comment`; no `review_hides` row exists. Updates `rating_half_stars`, `comment`, and `updated_at` in place. |
| `Visible` | `Visible` | `moderateUnhide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`; no `review_hides` row exists. Idempotent no-op keeping `visibility = 'visible'`. |
| `Visible` | `NoReview` | `authorSelfDelete()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; no `review_hides` row exists. Deletes `reviews` row permanently. |
| `Visible` | `Hidden` | `moderateHide()` | Caller holds `COHOST_BROWSER` (per-request allowlist verified) or `admin` `API Token`. Atomically inserts `review_hides` row for `(cocktail_id, author_user_id)` and sets `reviews.visibility = 'hidden'`. |
| `Visible` | `NoReview` | `moderateHardDelete()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Permanently deletes `reviews` row (no `review_hides` row present). |
| `Hidden` | `Hidden` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Updates `rating_half_stars`, `comment`, and `updated_at` in place while strictly preserving `visibility = 'hidden'` (`NFR-001`). |
| `Hidden` | `Hidden` | `moderateHide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`; `review_hides` row already exists. Idempotent no-op (optionally updates internal `reason`). |
| `Hidden` | `DeletedWithRetainedHide` | `authorSelfDelete()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Deletes `reviews` row (removing rating and comment) while **retaining** the `review_hides` row (`REV-002 [B1]`). |
| `Hidden` | `Visible` | `moderateUnhide()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Atomically deletes `review_hides` row for `(cocktail_id, author_user_id)` and sets `reviews.visibility = 'visible'`. |
| `Hidden` | `NoReview` | `moderateHardDelete()` | Caller holds `COHOST_BROWSER` or `admin` `API Token`. Atomically deletes both the `reviews` row and the `review_hides` row for `(cocktail_id, author_user_id)`, allowing a fresh `visible` Review later. |
| `DeletedWithRetainedHide` | `Hidden` | `authorUpsert()` | Caller is the same `author_user_id` with valid Guest Access + Google auth; `review_hides` row exists. Inserts new `reviews` row directly with `visibility = 'hidden'` (`REV-002 [B1]`, `NFR-001`). |
| `Visible` / `Hidden` / `DeletedWithRetainedHide` / `NoReview` | `[*]` | `cocktailCascadeDelete()` | Caller (`COHOST_BROWSER` or `admin` `API Token`) hard-deletes parent `Cocktail` (`DOM-003`). `ON DELETE CASCADE` atomically removes all `reviews` and `review_hides` rows for `cocktail_id`. |
| `Visible` / `Hidden` / `DeletedWithRetainedHide` | `[*]` | `bulkRemoveUserReviews()` | Caller (`COHOST_BROWSER` or `admin` `API Token`) executes guest removal request (`FLW-004`, `REV-002 [D6]`). Atomically deletes all `reviews` and `review_hides` rows for `author_user_id` and triggers `DOM-001` User Profile cleanup (removing guest profile and enqueuing avatar deletion when no longer referenced). |
