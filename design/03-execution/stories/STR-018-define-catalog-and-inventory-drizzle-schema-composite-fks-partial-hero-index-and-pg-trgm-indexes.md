---
id: STR-018
type: str
title: "Define Catalog and Inventory Drizzle Schema, Composite FKs, Partial Hero Index, and pg_trgm Indexes"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, DOM-003, DOM-004]
  governed_by: [NFR-002, NFR-003, NFR-004, ADR-001, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-018: Define Catalog and Inventory Drizzle Schema, Composite FKs, Partial Hero Index, and pg_trgm Indexes

## Goal

Define the authoritative Drizzle ORM table schemas, PostgreSQL 16 migration DDL, composite foreign keys, partial unique Hero Photo index, `DEFERRABLE INITIALLY DEFERRED` photo ordering constraint, and `pg_trgm`/GIN search indexes for all five `DOM-003` and `DOM-004` Catalog and Inventory tables, and export them from the shared schema barrel.

## Scope

**In Scope:**

- Drizzle ORM table definitions and exported TypeScript domain constants/types in `home-bar-app:src/db/schema/catalog.ts` for all five tables: `canonical_ingredients`, `stocked_bottles`, `cocktails`, `recipe_items`, and `cocktail_photos`.
- Versioned PostgreSQL 16 SQL migration (`home-bar-app:drizzle/<next>_catalog_and_inventory.sql`, using Drizzle Kit's next sequential migration number at merge time) enabling `pg_trgm` (`CREATE EXTENSION IF NOT EXISTS pg_trgm`), creating all five tables, `CHECK` constraints, `UNIQUE (id, ingredient_id)` on `stocked_bottles`, composite FK `(pinned_bottle_id, ingredient_id) REFERENCES stocked_bottles(id, ingredient_id) ON DELETE RESTRICT` on `recipe_items`, partial unique index `UNIQUE (cocktail_id) WHERE is_hero = true` on `cocktail_photos`, `CONSTRAINT cocktail_photos_cocktail_display_order_uniq UNIQUE (cocktail_id, display_order) DEFERRABLE INITIALLY DEFERRED`, case-insensitive unique indexes, and `pg_trgm` / array GIN indexes.
- Barrel re-export `export * from "./catalog";` in `home-bar-app:src/db/schema/index.ts`.

**Out of Scope:**

- Live Makeable calculation, brand-search query builders, and `CTR-003` in-process projections (owned by `STR-019`).
- HTTP route handlers and Zod API request/response schemas (owned by `STR-020`–`STR-022`).
- Cross-component tables (`reviews`, `review_hides` in `EPC-005`; `promotion_mode_settings`, `promotion_cocktail_overrides` in `EPC-006`; `media_deletion_outbox` in `EPC-001`).

## Target Files / Modules

- `home-bar-app:src/db/schema/catalog.ts` — Drizzle `pgTable` definitions for `canonical_ingredients`, `stocked_bottles`, `cocktails`, `recipe_items`, `cocktail_photos`, plus `INGREDIENT_CATEGORIES` and `UNMEASURED_UNITS` constants and inferred row types.
- `home-bar-app:src/db/schema/index.ts` — Adds `export * from "./catalog";` into the shared Drizzle schema barrel.
- `home-bar-app:drizzle/<next>_catalog_and_inventory.sql` — Versioned Drizzle Kit SQL migration (next sequential number at merge time) establishing `pg_trgm`, all 5 tables, composite FK, partial Hero unique index, deferred `display_order` unique constraint, and GIN indexes.

## Implementation Details

1. **Shared Constants (`src/db/schema/catalog.ts`, `DOM-003`, `DOM-004`):**
   - `export const INGREDIENT_CATEGORIES = ["spirit", "liqueur", "fortified_wine", "mixer", "juice", "syrup", "bitters", "garnish", "other"] as const;`
   - `export type IngredientCategory = (typeof INGREDIENT_CATEGORIES)[number];`
   - `export const UNMEASURED_UNITS = ["top", "rinse", "to taste", "garnish"] as const;`
   - `export type UnmeasuredUnit = (typeof UNMEASURED_UNITS)[number];`
   - All primary keys use PostgreSQL `uuid` storing application-generated UUIDv7 strings (`ADR-004`); never sequential integer PKs.

2. **Table 1 — `canonical_ingredients` (`DOM-004`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `name`: `text("name").notNull()` — `CHECK (char_length(btrim(name)) BETWEEN 1 AND 100)`
     - `category`: `text("category").notNull()` — `CHECK (category IN ('spirit','liqueur','fortified_wine','mixer','juice','syrup','bitters','garnish','other'))`
     - `direct_in_stock`: `boolean("direct_in_stock").notNull().default(false)`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - Indexes:
     - `CREATE UNIQUE INDEX canonical_ingredients_name_lower_uniq ON canonical_ingredients (LOWER(BTRIM(name)));`
     - `CREATE INDEX canonical_ingredients_name_trgm_idx ON canonical_ingredients USING GIN (name gin_trgm_ops);`
     - `CREATE INDEX canonical_ingredients_category_name_idx ON canonical_ingredients (category, name);`

3. **Table 2 — `stocked_bottles` (`DOM-004`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `ingredient_id`: `uuid("ingredient_id").notNull().references(() => canonicalIngredients.id, { onDelete: "restrict" })`
     - `brand_name`: `text("brand_name").notNull()` — `CHECK (char_length(btrim(brand_name)) BETWEEN 1 AND 120)`
     - `in_stock`: `boolean("in_stock").notNull().default(true)`
     - `note`: `text("note")` — `CHECK (note IS NULL OR char_length(btrim(note)) BETWEEN 1 AND 200)`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - Constraints & Indexes:
     - `CONSTRAINT stocked_bottles_id_ingredient_id_uniq UNIQUE (id, ingredient_id)` *(required target for `recipe_items` composite FK enforcing `conceptual-domain.md` Rule 2)*
     - `CREATE UNIQUE INDEX stocked_bottles_ingredient_brand_lower_uniq ON stocked_bottles (ingredient_id, LOWER(BTRIM(brand_name)));`
     - `CREATE INDEX stocked_bottles_brand_name_trgm_idx ON stocked_bottles USING GIN (brand_name gin_trgm_ops);`
     - `CREATE INDEX stocked_bottles_note_trgm_idx ON stocked_bottles USING GIN (note gin_trgm_ops);`
     - `CREATE INDEX stocked_bottles_ingredient_in_stock_idx ON stocked_bottles (ingredient_id, in_stock);`

4. **Table 3 — `cocktails` (`DOM-003`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `name`: `text("name").notNull()` — `CHECK (char_length(btrim(name)) BETWEEN 1 AND 120)`
     - `description`: `text("description")` — `CHECK (description IS NULL OR char_length(btrim(description)) BETWEEN 1 AND 500)`
     - `preparation_steps`: `text("preparation_steps").array().notNull()` — `CHECK (cardinality(preparation_steps) BETWEEN 1 AND 30)`
     - `preparation_notes`: `text("preparation_notes")` — `CHECK (preparation_notes IS NULL OR char_length(btrim(preparation_notes)) BETWEEN 1 AND 1000)`
     - `attribution`: `text("attribution")` — `CHECK (attribution IS NULL OR char_length(btrim(attribution)) BETWEEN 1 AND 200)`
     - `base_spirit`: `text("base_spirit")` — `CHECK (base_spirit IS NULL OR (char_length(base_spirit) BETWEEN 1 AND 50 AND base_spirit = LOWER(BTRIM(base_spirit))))`
     - `flavor_profiles`: `text("flavor_profiles").array().notNull().default(sql\`'{}'::text[]\`)` — `CHECK (cardinality(flavor_profiles) <= 10)`
     - `tags`: `text("tags").array().notNull().default(sql\`'{}'::text[]\`)` — `CHECK (cardinality(tags) <= 15)`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - Indexes:
     - `CREATE UNIQUE INDEX cocktails_name_lower_uniq ON cocktails (LOWER(BTRIM(name)));`
     - `CREATE INDEX cocktails_name_trgm_idx ON cocktails USING GIN (name gin_trgm_ops);`
     - `CREATE INDEX cocktails_description_trgm_idx ON cocktails USING GIN (description gin_trgm_ops);`
     - `CREATE INDEX cocktails_attribution_trgm_idx ON cocktails USING GIN (attribution gin_trgm_ops);`
     - `CREATE INDEX cocktails_flavor_profiles_gin_idx ON cocktails USING GIN (flavor_profiles);`
     - `CREATE INDEX cocktails_tags_gin_idx ON cocktails USING GIN (tags);`
     - `CREATE INDEX cocktails_base_spirit_idx ON cocktails (base_spirit);`

5. **Table 4 — `recipe_items` (`DOM-003`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `cocktail_id`: `uuid("cocktail_id").notNull().references(() => cocktails.id, { onDelete: "cascade" })`
     - `ingredient_id`: `uuid("ingredient_id").notNull().references(() => canonicalIngredients.id, { onDelete: "restrict" })`
     - `pinned_bottle_id`: `uuid("pinned_bottle_id")` *(nullable)*
     - `quantity`: `numeric("quantity", { precision: 8, scale: 3 })` *(nullable)*
     - `unit`: `text("unit").notNull()` — `CHECK (char_length(btrim(unit)) BETWEEN 1 AND 32)`
     - `preparation_note`: `text("preparation_note")` — `CHECK (preparation_note IS NULL OR char_length(btrim(preparation_note)) BETWEEN 1 AND 150)`
     - `is_required`: `boolean("is_required").notNull().default(true)`
     - `display_order`: `integer("display_order").notNull()` — `CHECK (display_order >= 0)`
   - Constraints & Indexes:
     - **Composite Foreign Key (`conceptual-domain.md` Rule 2):**
       ```sql
       CONSTRAINT recipe_items_pinned_bottle_fk
         FOREIGN KEY (pinned_bottle_id, ingredient_id)
         REFERENCES stocked_bottles (id, ingredient_id)
         ON DELETE RESTRICT
       ```
       *(PostgreSQL `MATCH SIMPLE` allows `pinned_bottle_id IS NULL` while strictly rejecting any non-null `pinned_bottle_id` whose `stocked_bottles.ingredient_id` does not equal `recipe_items.ingredient_id`, and blocks deleting any pinned bottle via `ON DELETE RESTRICT`.)*
     - **Named Ingredient Foreign Key:** declare the `ingredient_id` FK explicitly as `recipe_items_ingredient_id_fkey` (via Drizzle `foreignKey({ name })`, not the generated default name). `STR-021` maps `23503` races by these two constraint names.
     - **Quantity & Unmeasured-Unit Check (`DOM-003`):**
       ```sql
       CONSTRAINT recipe_items_quantity_unit_chk CHECK (
         (quantity IS NOT NULL AND quantity > 0)
         OR (quantity IS NULL AND LOWER(BTRIM(unit)) IN ('top', 'rinse', 'to taste', 'garnish'))
       )
       ```
     - Indexes:
       - `CREATE INDEX recipe_items_cocktail_order_idx ON recipe_items (cocktail_id, display_order, id);`
       - `CREATE INDEX recipe_items_ingredient_id_idx ON recipe_items (ingredient_id);`
       - `CREATE INDEX recipe_items_pinned_bottle_id_idx ON recipe_items (pinned_bottle_id) WHERE pinned_bottle_id IS NOT NULL;`

6. **Table 5 — `cocktail_photos` (`DOM-003`, `ADR-003`):**
   - Columns:
     - `id`: `uuid("id").primaryKey()`
     - `cocktail_id`: `uuid("cocktail_id").notNull().references(() => cocktails.id, { onDelete: "cascade" })`
     - `is_hero`: `boolean("is_hero").notNull().default(false)`
     - `display_order`: `integer("display_order").notNull()` — `CHECK (display_order >= 0)`
     - `alt_text`: `text("alt_text")` — `CHECK (alt_text IS NULL OR char_length(btrim(alt_text)) BETWEEN 1 AND 200)`
     - `mime_type`: `text("mime_type").notNull().default("image/webp")` — `CHECK (mime_type = 'image/webp')`
     - `thumb_width`: `integer("thumb_width").notNull()` — `CHECK (thumb_width > 0 AND thumb_width <= 640)`
     - `thumb_height`: `integer("thumb_height").notNull()` — `CHECK (thumb_height > 0 AND thumb_height <= 640)`
     - `thumb_byte_size`: `integer("thumb_byte_size").notNull()` — `CHECK (thumb_byte_size > 0)`
     - `detail_width`: `integer("detail_width").notNull()` — `CHECK (detail_width > 0 AND detail_width <= 1200)`
     - `detail_height`: `integer("detail_height").notNull()` — `CHECK (detail_height > 0 AND detail_height <= 1200)`
     - `detail_byte_size`: `integer("detail_byte_size").notNull()` — `CHECK (detail_byte_size > 0)`
     - `display_width`: `integer("display_width").notNull()` — `CHECK (display_width > 0 AND display_width <= 2048)`
     - `display_height`: `integer("display_height").notNull()` — `CHECK (display_height > 0 AND display_height <= 2048)`
     - `display_byte_size`: `integer("display_byte_size").notNull()` — `CHECK (display_byte_size > 0)`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
   - Constraints & Indexes:
     - **Single-Hero Partial Unique Index (`DOM-003` Invariant 3):**
       ```sql
       CREATE UNIQUE INDEX cocktail_photos_one_hero_per_cocktail_uniq
         ON cocktail_photos (cocktail_id)
         WHERE is_hero = true;
       ```
     - **Deferrable Unique Display Order (`DOM-003` Invariant 10):**
       ```sql
       CONSTRAINT cocktail_photos_cocktail_display_order_uniq
         UNIQUE (cocktail_id, display_order)
         DEFERRABLE INITIALLY DEFERRED
       ```
       *(Enables atomic in-place `display_order = display_order + 1` collision shifts on `POST` and contiguous `0..N-1` swaps on `PUT .../photos/order` inside a single transaction without transient `23505` errors, while guaranteeing uniqueness at commit.)*
     - Ordering & Hero-promotion lookup index:
       `CREATE INDEX cocktail_photos_cocktail_order_tiebreak_idx ON cocktail_photos (cocktail_id, display_order ASC, created_at ASC, id ASC);`

7. **Migration Idempotency & Drizzle Barrel:**
   - Place `CREATE EXTENSION IF NOT EXISTS pg_trgm;` at the top of the generated migration so fresh PostgreSQL 16 databases in CI and Railway Hobby apply cleanly via `npm run db:migrate`.
   - **Hand-written SQL:** review the generated file and add by hand what Drizzle Kit does not emit: the `pg_trgm` extension, the `DEFERRABLE INITIALLY DEFERRED` `UNIQUE` constraint, and the partial unique Hero index or `gin_trgm_ops` indexes wherever the generated SQL omits or alters them.
   - Export all five tables and Drizzle `relations(...)` definitions from `src/db/schema/catalog.ts` and re-export `* from "./catalog"` in `src/db/schema/index.ts`.

## Acceptance Criteria

- [ ] `npm run db:migrate` applies the `<next>_catalog_and_inventory.sql` migration cleanly on a fresh PostgreSQL 16 instance, enabling `pg_trgm` and creating all five tables, check constraints, FKs, and indexes with zero warnings or errors.
- [ ] Inserting a `recipe_items` row whose `pinned_bottle_id` belongs to a different `canonical_ingredients.id` fails natively at PostgreSQL with SQLSTATE `23503` (`recipe_items_pinned_bottle_fk`), while `pinned_bottle_id = NULL` succeeds.
- [ ] Deleting a `canonical_ingredients` row referenced by a `recipe_items` or `stocked_bottles` row, or deleting a `stocked_bottles` row pinned by a `recipe_items` row, fails natively with SQLSTATE `23503` (`ON DELETE RESTRICT`).
- [ ] Inserting a second `cocktail_photos` row with `is_hero = true` for the same `cocktail_id` fails with SQLSTATE `23505` (`cocktail_photos_one_hero_per_cocktail_uniq`), while multiple `is_hero = false` rows succeed.
- [ ] Swapping `display_order` values (`0 ↔ 1`) or shifting `display_order = display_order + 1` across existing rows inside one transaction succeeds without transient `23505` errors under `DEFERRABLE INITIALLY DEFERRED`, while committing duplicate `(cocktail_id, display_order)` fails at `COMMIT` with SQLSTATE `23505`.
- [ ] Case-insensitive duplicate `cocktails.name`, `canonical_ingredients.name`, and `(ingredient_id, brand_name)` on `stocked_bottles` fail with SQLSTATE `23505` even with leading/trailing whitespace differences; identical `brand_name` under two distinct `ingredient_id`s succeeds.
- [ ] `recipe_items` accepts `quantity = NULL` strictly for `"top"`, `"rinse"`, `"to taste"`, and `"garnish"` (case-insensitive) and rejects `quantity = NULL` for `"oz"` or `quantity <= 0` with SQLSTATE `23514`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `recipe_items` inserted with `pinned_bottle_id` belonging to Gin while `ingredient_id` is Vodka | Rejected by `recipe_items_pinned_bottle_fk` with PostgreSQL SQLSTATE `23503`. |
| `recipe_items` inserted with `quantity: null, unit: "oz"` or `quantity: 0, unit: "oz"` | Rejected by `recipe_items_quantity_unit_chk` with PostgreSQL SQLSTATE `23514`. |
| Two `cocktails` rows inserted with `"Negroni"` and `"  negroni "` | Second insert rejected by `cocktails_name_lower_uniq` with PostgreSQL SQLSTATE `23505`. |
| Two `stocked_bottles` rows with `"House Reserve"` under two different `CanonicalIngredient` rows | Allowed; uniqueness is scoped to `(ingredient_id, LOWER(BTRIM(brand_name)))`. |
| Deleting a `cocktails` row directly in SQL | Cascades atomically to `recipe_items` and `cocktail_photos` (`ON DELETE CASCADE`) without touching `canonical_ingredients` or `stocked_bottles`. |
| Attempting to insert a `cocktail_photos` row with `mime_type = "image/jpeg"` or `thumb_width = 800` | Rejected by PostgreSQL `CHECK` constraint (SQLSTATE `23514`). |
| Bulk `UPDATE cocktail_photos SET display_order = display_order + 1` inside a transaction | Succeeds cleanly because `cocktail_photos_cocktail_display_order_uniq` is `DEFERRABLE INITIALLY DEFERRED`. |

## Verification

- Story prerequisite: `STR-002`.
- Verified by `VER-004` (`home-bar-app:tests/catalog/schema.integration.test.ts`, Cases `T1`–`T4`) executed via `npm run test:integration -- tests/catalog/schema.integration.test.ts` in `home-bar-app`.
