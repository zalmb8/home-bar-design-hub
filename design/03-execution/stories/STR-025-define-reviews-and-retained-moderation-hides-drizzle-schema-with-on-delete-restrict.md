---
id: STR-025
type: str
title: "Define Reviews and Retained Moderation Hides Drizzle Schema with ON DELETE RESTRICT"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-005]
  implements: [CMP-003, DOM-005]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# STR-025: Define Reviews and Retained Moderation Hides Drizzle Schema with ON DELETE RESTRICT

## Goal

Define the Drizzle ORM PostgreSQL 16 schema, versioned Drizzle Kit SQL migration, and schema-barrel export for the two `DOM-005` tables (`reviews` and `review_hides`) with exact UUIDv7 primary keys, half-star and plain-text length `CHECK` constraints, `UNIQUE (cocktail_id, author_user_id)` uniqueness, `cocktail_id ON DELETE CASCADE`, **`author_user_id ON DELETE RESTRICT`** two-step guest-purge guards, moderator attribution `CHECK`, and partial/moderation indexes.

## Scope

**In Scope:**

- Drizzle table definitions (`pgTable`), typed row/insert exports, constraints, and indexes for `reviews` and `review_hides` in `home-bar-app:src/db/schema/reviews.ts`.
- Versioned Drizzle Kit SQL migration under `home-bar-app:drizzle/` creating `reviews`, `review_hides`, every `CHECK` constraint, `UNIQUE` constraint, foreign-key referential action, partial visible index, and moderation index.
- Exporting `* from "./reviews"` in `home-bar-app:src/db/schema/index.ts` (activating the slot reserved by `STR-002`).

**Out of Scope:**

- `user_profiles` and `api_tokens` table definitions (`src/db/schema/access.ts`, owned by `EPC-002` / `STR-006`) and `cocktails` table definition (`src/db/schema/catalog.ts`, owned by `EPC-004` / `STR-018`); `reviews.ts` imports their exported table symbols (`userProfiles`, `apiTokens`, `cocktails`).
- In-process SQL read/export projections (`STR-026`), Review upsert/self-delete services (`STR-027`), and Moderation services (`STR-028`).
- Promotion Mode and `media_deletion_outbox` schemas (`EPC-001`, `EPC-006`).

## Target Files / Modules

- `home-bar-app:src/db/schema/reviews.ts` — Drizzle PostgreSQL 16 schema for `reviews` and `review_hides`, exact constraints, indexes, and exported TypeScript types (`ReviewRow`, `NewReviewRow`, `ReviewHideRow`, `NewReviewHideRow`, `ReviewVisibility`, `ReviewHideActorType`).
- `home-bar-app:drizzle/<next>_reviews_and_moderation_schema.sql` — Versioned SQL migration generated from `src/db/schema/reviews.ts`, using Drizzle Kit's next sequential number at merge time (add hand-written SQL for any partial index Drizzle Kit omits).
- `home-bar-app:src/db/schema/index.ts` — Re-export `export * from "./reviews";` inside the canonical 18-table Drizzle schema barrel.

## Implementation Details

1. **UUIDv7 & Enum Conventions (`ADR-004`, `DOM-005`):**
   - Both `reviews.id` and `review_hides.id` use `uuid("id").primaryKey()` populated in application code with time-ordered **UUIDv7** strings (never PostgreSQL `SERIAL` or `BIGSERIAL`).
   - Use `varchar` columns constrained by explicit PostgreSQL `CHECK` constraints (matching `STR-006`'s Drizzle convention) typed with Drizzle `.$type<...>()` unions:
     - `export type ReviewVisibility = "visible" | "hidden";`
     - `export type ReviewHideActorType = "cohost" | "api_token";`
   - Never store `verified_email` or OAuth tokens in either table (`DOM-005` Business Invariant 9).
2. **Table 1: `reviews` (`src/db/schema/reviews.ts`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `cocktailId`: `uuid("cocktail_id").notNull().references(() => cocktails.id, { onDelete: "cascade" })`
     - `authorUserId`: `uuid("author_user_id").notNull().references(() => userProfiles.id, { onDelete: "restrict" })` *(**`ON DELETE RESTRICT`** prevents a `UserProfile` purge from silently cascade-wiping Reviews; enforces `DOM-001` Invariant 7 and `REV-002 [D6]`)*
     - `ratingHalfStars`: `smallint("rating_half_stars").notNull()` *(PostgreSQL `INT2`, logical decimal `rating = rating_half_stars / 2.0`)*
     - `comment`: `text("comment")` *(nullable plain text)*
     - `visibility`: `varchar("visibility", { length: 16 }).$type<ReviewVisibility>().notNull().default("visible")`
     - `createdAt`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updatedAt`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - Constraints & Indexes:
     - `uq_reviews_cocktail_author`: `unique("uq_reviews_cocktail_author").on(table.cocktailId, table.authorUserId)` — enforces at most **one** active `Review` per user per Cocktail (`DOM-005` Invariant 1).
     - `chk_reviews_rating_half_stars`: ``check("chk_reviews_rating_half_stars", sql`${table.ratingHalfStars} BETWEEN 2 AND 10`)`` — enforces `1.0–5.0` stars in exact `0.5`-star steps.
     - `chk_reviews_comment_length`: ``check("chk_reviews_comment_length", sql`${table.comment} IS NULL OR char_length(${table.comment}) BETWEEN 1 AND 1000`)`` — enforces `<= 1000` Unicode code points and rejects empty strings (`""`).
     - `chk_reviews_visibility`: ``check("chk_reviews_visibility", sql`${table.visibility} IN ('visible', 'hidden')`)``.
     - `idx_reviews_cocktail_visible`: partial index ``index("idx_reviews_cocktail_visible").on(table.cocktailId, desc(table.updatedAt), asc(table.id)).where(sql`${table.visibility} = 'visible'`)`` — accelerates visible Review listing (with deterministic `id ASC` tie-breaker), live **Aggregate Rating** SQL aggregation, and **High-Rater Comment** projection (`NFR-003`).
     - `idx_reviews_moderation_queue`: `index("idx_reviews_moderation_queue").on(table.visibility, desc(table.updatedAt), asc(table.id))` — accelerates Co-Host / `admin` Moderation Queue filtering and deterministic pagination.
     - `idx_reviews_author`: `index("idx_reviews_author").on(table.authorUserId)` — accelerates Step-1 per-guest bulk removal (`FLW-004`, `REV-002 [D6]`) and `getUserReviewAndHideCounts`.
3. **Table 2: `review_hides` (`src/db/schema/reviews.ts`):**
   - Retained soft-hide moderation tombstone independent of active `reviews` row presence (`DOM-005` Invariants 2–4, `REV-002 [B1]`).
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `cocktailId`: `uuid("cocktail_id").notNull().references(() => cocktails.id, { onDelete: "cascade" })`
     - `authorUserId`: `uuid("author_user_id").notNull().references(() => userProfiles.id, { onDelete: "restrict" })` *(**`ON DELETE RESTRICT`** prevents a `UserProfile` purge from silently cascade-wiping retained moderation tombstones; enforces `DOM-001` Invariant 7 and `REV-002 [D6]`)*
     - `hiddenAt`: `timestamp("hidden_at", { withTimezone: true }).notNull().defaultNow()`
     - `hiddenByActorType`: `varchar("hidden_by_actor_type", { length: 16 }).$type<ReviewHideActorType>().notNull()`
     - `hiddenByUserId`: `uuid("hidden_by_user_id").references(() => userProfiles.id, { onDelete: "set null" })` *(nullable; populated for `'cohost'`, `NULL` for `'api_token'` or after a former Co-Host profile purge)*
     - `hiddenByApiTokenId`: `uuid("hidden_by_api_token_id").references(() => apiTokens.id, { onDelete: "set null" })` *(nullable; populated for `'api_token'`, `NULL` for `'cohost'`; strictly excluded from `NFR-004` portable exports)*
     - `reason`: `text("reason")` *(nullable internal moderation note)*
   - Constraints & Indexes:
     - `uq_review_hides_cocktail_author`: `unique("uq_review_hides_cocktail_author").on(table.cocktailId, table.authorUserId)` — enforces at most one retained tombstone per `(cocktail_id, author_user_id)`.
     - `chk_review_hides_actor_type`: ``check("chk_review_hides_actor_type", sql`${table.hiddenByActorType} IN ('cohost', 'api_token')`)``.
     - `chk_review_hides_moderator_attribution`: ``check("chk_review_hides_moderator_attribution", sql`(${table.hiddenByActorType} = 'cohost' AND ${table.hiddenByApiTokenId} IS NULL) OR (${table.hiddenByActorType} = 'api_token' AND ${table.hiddenByUserId} IS NULL)`)`` — enforces exact `DOM-005` attribution symmetry while remaining compatible with `ON DELETE SET NULL` when a former Co-Host profile is purged or during backup restore (`hidden_by_user_id IS NULL` stays valid when `hidden_by_actor_type = 'cohost'`).
     - `chk_review_hides_reason_length`: ``check("chk_review_hides_reason_length", sql`${table.reason} IS NULL OR char_length(${table.reason}) BETWEEN 1 AND 250`)`` — enforces `<= 250` Unicode code points and rejects empty strings (`""`).
     - `idx_review_hides_author`: `index("idx_review_hides_author").on(table.authorUserId)` — accelerates Step-1 per-guest bulk cleanup, `getUserReviewAndHideCounts`, and `authorUserId` filtering.
     - `idx_review_hides_hidden_at`: `index("idx_review_hides_hidden_at").on(desc(table.hiddenAt), asc(table.id))` — accelerates deterministic paginated `GET /api/v1/moderation/hides` inspection.
   - **Explicit FK constraint names** (declare with Drizzle `foreignKey({ name })`, not generated defaults): `reviews_cocktail_id_fkey`, `reviews_author_user_id_fkey`, `review_hides_cocktail_id_fkey`, `review_hides_author_user_id_fkey`, `review_hides_hidden_by_user_id_fkey`, `review_hides_hidden_by_api_token_id_fkey`. `STR-027` maps `23503` races by these names, and `STR-005`'s restore relies on the last one.
4. **Schema Barrel Integration (`src/db/schema/index.ts`):**
   - Add `export * from "./reviews";` so `drizzle(pool, { schema })` in `src/db/index.ts` and `drizzle.config.ts` recognize `reviews` and `reviewHides` across all modules and migrations.

## Acceptance Criteria

- [ ] `npm run db:migrate` applies cleanly on PostgreSQL 16 (after `access` and `catalog` tables exist) creating `reviews` and `review_hides` with every column, `UNIQUE` constraint, `CHECK` constraint, foreign-key referential action, partial visible index, and moderation index defined in `DOM-005`.
- [ ] PostgreSQL rejects `reviews.rating_half_stars` values `< 2` or `> 10` (e.g., `1`, `11`), empty string `comment = ''`, `comment` exceeding `1000` Unicode code points, and duplicate `(cocktail_id, author_user_id)` rows at the constraint layer (`23514` / `23505`).
- [ ] PostgreSQL rejects `review_hides` rows with empty string `reason = ''`, `reason` exceeding `250` Unicode code points, duplicate `(cocktail_id, author_user_id)`, or conflicting moderator attribution (`hidden_by_actor_type = 'cohost'` with non-null `hidden_by_api_token_id`, or `'api_token'` with non-null `hidden_by_user_id`).
- [ ] Attempting to `DELETE FROM user_profiles WHERE id = $authorId` while either a `reviews` row OR a `review_hides` row (including an orphaned `DeletedWithRetainedHide` tombstone with `0` `reviews` rows) references `author_user_id` fails deterministically with PostgreSQL foreign-key violation `23503` (`ON DELETE RESTRICT`).
- [ ] Deleting a `user_profiles` row referenced only by `review_hides.hidden_by_user_id` succeeds and sets `hidden_by_user_id = NULL` (`ON DELETE SET NULL`) without violating `chk_review_hides_moderator_attribution`.
- [ ] Deleting a `cocktails` row atomically cascade-deletes all referencing `reviews` and `review_hides` rows (`ON DELETE CASCADE`).
- [ ] `src/db/schema/index.ts` exports `reviews` and `reviewHides` alongside all sibling table schemas with zero TypeScript errors (`npm run typecheck`).

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `DELETE FROM user_profiles` when user has `0` `reviews` rows but `1` orphaned `review_hides` tombstone (`DeletedWithRetainedHide`) | Blocked at the database layer by `review_hides.author_user_id ON DELETE RESTRICT` (SQLSTATE `23503`), preventing silent loss of moderation tombstones. |
| `comment` contains `1000` multi-byte Unicode emoji/accented code points (e.g., `1000` `🍸` characters = `4000` UTF-8 bytes) | Accepted by PostgreSQL `char_length(comment) BETWEEN 1 AND 1000` because `char_length()` counts Unicode code points, matching `CTR-005`'s code-point cap. |
| `comment` or `reason` inserted as `""` (empty string) instead of `NULL` | Rejected by `chk_reviews_comment_length` / `chk_review_hides_reason_length` (SQLSTATE `23514`); service layer normalizes empty/whitespace-only strings to `NULL`. |
| Former Co-Host's `UserProfile` is purged while `review_hides` rows retain `hidden_by_actor_type = 'cohost'` and `hidden_by_user_id = $formerCoHostId` | `ON DELETE SET NULL` updates `hidden_by_user_id` to `NULL`; `chk_review_hides_moderator_attribution` remains satisfied (`hidden_by_actor_type = 'cohost' AND hidden_by_api_token_id IS NULL`). |
| `review_hides` row inserted with `hidden_by_actor_type = 'api_token'` and non-null `hidden_by_user_id` | Rejected by `chk_review_hides_moderator_attribution` (SQLSTATE `23514`). |
| Parent `cocktails` row hard-deleted while Reviews and retained hides exist | `ON DELETE CASCADE` on both `reviews.cocktail_id` and `review_hides.cocktail_id` removes all child rows atomically inside the Cocktail delete transaction. |

## Verification

- Story prerequisites: `STR-002`, `STR-006` (`userProfiles`, `apiTokens`), `STR-018` (`cocktails`).
- Verified by `VER-005` cases `T1` (Drizzle migration, all `CHECK` & `UNIQUE` constraints, partial/moderation indexes, `1000`-code-point Unicode `char_length` check) and `T2` (`cocktail_id ON DELETE CASCADE`, `author_user_id ON DELETE RESTRICT` on both active Reviews and orphaned `review_hides` tombstones, and `hidden_by_user_id` / `hidden_by_api_token_id` `ON DELETE SET NULL`) in `home-bar-app:tests/reviews/schema-constraints.integration.test.ts`.
