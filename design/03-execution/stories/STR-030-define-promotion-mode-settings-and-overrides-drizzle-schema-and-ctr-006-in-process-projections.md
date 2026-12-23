---
id: STR-030
type: str
title: "Define Promotion Mode Settings and Overrides Drizzle Schema and CTR-006 In-Process Projections"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-006]
  implements: [CMP-004, CTR-006, DOM-006]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# STR-030: Define Promotion Mode Settings and Overrides Drizzle Schema and CTR-006 In-Process Projections

## Goal

Define the Drizzle ORM PostgreSQL 16 schema and versioned migration for `promotion_mode_settings` and `promotion_cocktail_overrides` (`DOM-006`), wire the schema barrel in `src/db/schema/index.ts`, and implement all three typed `CTR-006` in-process service projections consumed by `CMP-005` (`isCocktailExcludedFromPromotion`, `getExcludedCocktailIds`, and `getPromotionExportProjection`).

## Scope

**In Scope:**

- Drizzle PostgreSQL 16 table definitions, `CHECK` constraints, `ON DELETE CASCADE` foreign key to `cocktails.id`, indexes, and typed row/insert exports in `home-bar-app:src/db/schema/promotion.ts`.
- Exporting `* from "./promotion";` from the canonical 18-table schema barrel `home-bar-app:src/db/schema/index.ts` (`STR-002`).
- Versioned Drizzle Kit SQL migration under `home-bar-app:drizzle/` creating both tables, all `CHECK` constraints, lookup/ordering indexes, and the idempotent singleton seed row (`id = 1`, defaults `15` / `true` / `5`).
- Read-only `CTR-006` in-process projections in `home-bar-app:src/modules/promotion/projections.ts` (`isCocktailExcludedFromPromotion`, `getExcludedCocktailIds`, `getPromotionExportProjection`) plus an idempotent `ensurePromotionModeSettings` bootstrap helper for write paths and test setups.

**Out of Scope:**

- HTTP Route Handlers (`/api/v1/promotion/deck`, `/preview`, `/settings`) and Promotion Deck assembly logic (owned by `STR-031`).
- `cocktails` table definition in `src/db/schema/catalog.ts` (owned by `EPC-004` / `STR-018`; referenced via its `DOM-003` primary key `cocktails.id`).
- `CMP-005` gated media streaming and portable `.tar.gz` export consumers (owned by `EPC-003` / `STR-016` and `STR-017`).

## Story Dependencies

`STR-002` (schema barrel, `DbExecutor`), `STR-003` (`formatUtcIso`), `STR-018` (`cocktails` table).

## Target Files / Modules

- `home-bar-app:src/db/schema/promotion.ts` — Drizzle schema for `promotion_mode_settings` and `promotion_cocktail_overrides`, `CHECK` constraints, indexes, and canonical default constants.
- `home-bar-app:src/db/schema/index.ts` — Re-export `* from "./promotion";` alongside the other domain schema modules.
- `home-bar-app:drizzle/<next-sequence>_promotion_mode_schema.sql` — Versioned PostgreSQL 16 migration, using the next sequential filename Drizzle Kit assigns at merge time (never a hardcoded number), including the idempotent `promotion_mode_settings` singleton seed.
- `home-bar-app:src/modules/promotion/projections.ts` — Typed `CTR-006` in-process exports consumed by `CMP-005` (`isCocktailExcludedFromPromotion`, `getExcludedCocktailIds`, `getPromotionExportProjection`) and `ensurePromotionModeSettings`.

## Implementation Details

1. **Drizzle Schema & Database Constraints (`src/db/schema/promotion.ts`, `DOM-006`):**
   - Import `cocktails` from `./catalog` (`DOM-003`) and Drizzle PostgreSQL primitives (`pgTable`, `integer`, `boolean`, `varchar`, `uuid`, `timestamp`, `check`, `index`) plus `sql` from `drizzle-orm`.
   - Export canonical default and bound constants shared by `STR-031`, `STR-032`, `STR-033`, and `STR-034`:
     - `PROMOTION_SETTINGS_SINGLETON_ID = 1`
     - `DEFAULT_SLIDE_DURATION_SECONDS = 15`, `MIN_SLIDE_DURATION_SECONDS = 5`, `MAX_SLIDE_DURATION_SECONDS = 60`
     - `DEFAULT_ROTATE_COMMENTS_WITHIN_SLIDE = true`
     - `DEFAULT_COMMENT_ROTATION_SECONDS = 5`, `MIN_COMMENT_ROTATION_SECONDS = 3`, `MAX_COMMENT_ROTATION_SECONDS = 20`
     - `MAX_PROMOTION_OVERRIDE_IDS = 500`
   - **`promotion_mode_settings`** *(persisted single-household singleton)*:
     - `id`: `integer("id").primaryKey().default(1)` — `CHECK (id = 1)`
     - `slide_duration_seconds`: `integer("slide_duration_seconds").notNull().default(15)` — `CHECK (slide_duration_seconds BETWEEN 5 AND 60)`
     - `rotate_comments_within_slide`: `boolean("rotate_comments_within_slide").notNull().default(true)`
     - `comment_rotation_seconds`: `integer("comment_rotation_seconds").notNull().default(5)` — `CHECK (comment_rotation_seconds BETWEEN 3 AND 20)`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - **`promotion_cocktail_overrides`** *(mutually exclusive per-Cocktail overrides, resolving `REV-002 [D2]`)*:
     - `cocktail_id`: `uuid("cocktail_id").primaryKey().references(() => cocktails.id, { onDelete: "cascade" })` — Primary key uniqueness structurally guarantees at most one override per Cocktail (a Cocktail can never be both `pinned` and `excluded`). Deleting a Cocktail cascades and removes its override automatically.
     - `override_type`: `varchar("override_type", { length: 16 }).notNull()` — `CHECK (override_type IN ('pinned', 'excluded'))`
     - `pin_order`: `integer("pin_order")` *(nullable)* — `CHECK ((override_type = 'pinned' AND pin_order IS NOT NULL AND pin_order >= 0) OR (override_type = 'excluded' AND pin_order IS NULL))`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
     - Index `idx_promotion_overrides_type_order` on `(override_type, pin_order, cocktail_id)` to accelerate both `override_type = 'excluded'` lookups (`CMP-005` media gating) and deterministic `override_type ASC, pin_order ASC NULLS LAST, cocktail_id ASC` export/deck reads.
2. **Versioned Migration & Idempotent Singleton Seed (`drizzle/<next-sequence>_promotion_mode_schema.sql`):**
   - Generate SQL via `npm run db:generate` and append the idempotent singleton seed statement inside the same migration so every freshly migrated PostgreSQL 16 database starts with the canonical `id = 1` row:
     ```sql
     INSERT INTO promotion_mode_settings (
       id,
       slide_duration_seconds,
       rotate_comments_within_slide,
       comment_rotation_seconds
     )
     VALUES (1, 15, true, 5)
     ON CONFLICT (id) DO NOTHING;
     ```
   - Export `ensurePromotionModeSettings(txOrDb?: DbExecutor): Promise<PromotionModeSettingsRow>` in `src/modules/promotion/projections.ts` executing `INSERT ... ON CONFLICT (id) DO NOTHING` followed by `SELECT ... WHERE id = 1` for writable call sites (such as `PUT /api/v1/promotion/settings` or post-restore initialization).
3. **Schema Barrel Wiring (`src/db/schema/index.ts`):**
   - Add `export * from "./promotion";` inside the reserved `EPC-006` slot of `home-bar-app:src/db/schema/index.ts` so Drizzle Kit and `src/db/index.ts` include both `promotion_mode_settings` and `promotion_cocktail_overrides`.
4. **Typed `CTR-006` In-Process Service Projections (`src/modules/promotion/projections.ts`, consumed by `CMP-005`):**
   - Export the exact TypeScript interfaces defined in `CTR-006`:
     ```ts
     export interface ExportedPromotionModeSettings {
       slideDurationSeconds: number;
       rotateCommentsWithinSlide: boolean;
       commentRotationSeconds: number;
       updatedAt: string; // ISO-8601 UTC Z via formatUtcIso()
     }

     export interface ExportedPromotionCocktailOverride {
       cocktailId: string;
       overrideType: "pinned" | "excluded";
       pinOrder: number | null; // 0..N-1 for pinned, null for excluded
       updatedAt: string;       // ISO-8601 UTC Z via formatUtcIso()
     }

     export interface PromotionExportProjection {
       promotionModeSettings: ExportedPromotionModeSettings;
       promotionCocktailOverrides: ExportedPromotionCocktailOverride[];
     }
     ```
   - **`isCocktailExcludedFromPromotion(cocktailId: string, txOrDb: DbExecutor = db): Promise<boolean>`:**
     - Executes a single indexed `SELECT 1 FROM promotion_cocktail_overrides WHERE cocktail_id = $cocktailId AND override_type = 'excluded' LIMIT 1`.
     - Returns `true` iff a matching `excluded` row exists; returns `false` for pinned, unoverridden, or nonexistent `cocktailId`s.
     - Consumed by `CMP-005` (`STR-016`) `GET /api/v1/media/cocktails/{photoId}/{variant}` when scoping active `DISPLAY_SESSION` (`hb_display`) requests (`REV-002 [D5]`).
   - **`getExcludedCocktailIds(txOrDb: DbExecutor = db): Promise<Set<string>>`:**
     - Executes `SELECT cocktail_id FROM promotion_cocktail_overrides WHERE override_type = 'excluded'` and returns `new Set(rows.map((r) => r.cocktailId))`.
     - Consumed by `CMP-005` (`STR-016`) `GET /api/v1/media/avatars/{userId}/{avatarHash16}` to verify `DISPLAY_SESSION` High-Rater avatar eligibility.
   - **`getPromotionExportProjection(txOrDb: DbExecutor = db): Promise<PromotionExportProjection>`:**
     - **Strictly read-only (zero `INSERT`/`UPDATE` statements):** `STR-017` invokes `getPromotionExportProjection(tx)` inside a PostgreSQL `REPEATABLE READ READ ONLY` transaction; issuing any write inside `tx` would fail with PostgreSQL SQLSTATE `25006` (`read_only_sql_transaction`).
     - Queries `promotion_mode_settings` (`WHERE id = 1`) and `promotion_cocktail_overrides` ordered deterministically via `ORDER BY override_type ASC, pin_order ASC NULLS LAST, cocktail_id ASC` (`excluded` rows before `pinned` rows alphabetically by `override_type`, with `pinned` rows ordered by `pin_order ASC, cocktail_id ASC`, matching `CTR-006` verbatim).
     - Maps explicitly allowlisted fields using `formatUtcIso()` (`src/lib/http/headers.ts`) for ISO-8601 UTC `Z` timestamps, omitting any derived `PromotionDeck`, `ETag`, or Rolling QR Token state (`DOM-006` Invariant 10, `NFR-004`).
     - If row `id = 1` is unexpectedly absent in a fresh empty database during a `READ ONLY` call, falls back deterministically to `{ slideDurationSeconds: 15, rotateCommentsWithinSlide: true, commentRotationSeconds: 5, updatedAt: formatUtcIso(new Date(0)) }` without issuing any write.

## Acceptance Criteria

- [ ] Migrating a clean PostgreSQL 16 database creates `promotion_mode_settings` (with seeded singleton row `id = 1`, `slide_duration_seconds = 15`, `rotate_comments_within_slide = true`, `comment_rotation_seconds = 5`) and `promotion_cocktail_overrides` with `idx_promotion_overrides_type_order`, and re-running the seed statement is idempotent.
- [ ] PostgreSQL rejects invalid inserts with SQLSTATE `23514` (`check_violation`): `promotion_mode_settings.id = 2`, `slide_duration_seconds` of `4` or `61`, `comment_rotation_seconds` of `2` or `21`, `override_type = 'hidden'`, `('pinned', NULL)`, `('pinned', -1)`, and `('excluded', 0)`.
- [ ] Inserting two override rows for the same `cocktail_id` fails with SQLSTATE `23505` (`unique_violation`); deleting a parent `cocktails` row automatically removes its `promotion_cocktail_overrides` row via `ON DELETE CASCADE`.
- [ ] `isCocktailExcludedFromPromotion(cocktailId)` returns `true` strictly for `override_type = 'excluded'` rows and `false` for `pinned`, unoverridden, or unknown UUIDs.
- [ ] `getExcludedCocktailIds()` returns the exact `Set<string>` of all `excluded` Cocktail IDs and excludes all `pinned` Cocktail IDs.
- [ ] `getPromotionExportProjection(tx)` executes cleanly inside a PostgreSQL `REPEATABLE READ READ ONLY` transaction with zero writes, returning exact `CTR-006` camelCase fields, UTC `Z` timestamps, and deterministic `overrideType ASC, pinOrder ASC NULLS LAST, cocktailId ASC` ordering.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Concurrent or repeated execution of singleton migration seed / `ensurePromotionModeSettings` | `ON CONFLICT (id) DO NOTHING` succeeds cleanly without modifying existing Household Co-Host settings. |
| `getPromotionExportProjection(tx)` called inside `STR-017`'s `REPEATABLE READ READ ONLY` transaction | Performs strictly `SELECT` queries (never `INSERT`), succeeding with `0` SQLSTATE `25006` errors even if row `id = 1` is absent. |
| `promotion_cocktail_overrides` has `0` rows | `getExcludedCocktailIds()` returns empty `Set` (`size === 0`); `getPromotionExportProjection()` returns `promotionCocktailOverrides: []`. |
| Parent `Cocktail` is hard-deleted in `DOM-003` while pinned or excluded | `ON DELETE CASCADE` deletes the override row atomically inside the parent delete transaction with zero orphaned overrides. |
| PostgreSQL connection failure during any projection call | Propagates DB error cleanly so calling routes fail closed with `503 SERVICE_UNAVAILABLE` (`retryable: true`) without caching stale state. |
| `scripts/backup-raw.sh` requires all 10 portable tables *(routed from `STR-025` review `RES-N4`)* | Once `STR-030` lands `promotion_mode_settings` and `promotion_cocktail_overrides`, verify `scripts/backup-raw.sh` succeeds end-to-end against a purely `npm run db:migrate`-provisioned database with zero fixture DDL. |

## Verification

- Verified by `VER-006` (`home-bar-app:tests/promotion/schema-projections.integration.test.ts`, Cases `T1`–`T3`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/promotion/schema-projections.integration.test.ts` in `home-bar-app`.
