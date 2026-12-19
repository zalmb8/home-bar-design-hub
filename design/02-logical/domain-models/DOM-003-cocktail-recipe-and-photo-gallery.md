---
id: DOM-003
type: dom
title: "Cocktail, Recipe, and Photo Gallery"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [CMP-002]
  governed_by: [NFR-002, NFR-003, NFR-004, ADR-001, ADR-003, ADR-004]
---

# DOM-003: Cocktail, Recipe, and Photo Gallery

## Overview

Owns the core persisted drink aggregate in **Home Bar** (`CMP-002`): **Cocktail**, its ordered **Recipe Items**, and its standardized **Cocktail Photo** gallery (including **Hero Photo** designation and stripped WebP derivative metadata per `ADR-003`). All records live in PostgreSQL 16+ via Drizzle ORM (`ADR-001`), remain structured for open-format JSON export (`NFR-004`), and enforce `conceptual-domain.md` Rules 2, 6, 8, and 10 at both the database and transaction layers.

This model explicitly resolves **`REV-002 [D1]`** (Hero Photo deletion invariant when other photos remain in the gallery).

## Logical Attributes

### Cocktail (`cocktails`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUIDv7 | Yes | Immutable primary identifier (`ADR-004`); never sequential integers |
| `name` | String (`1–120`) | Yes | Trimmed non-empty; unique case-insensitively (`UNIQUE (LOWER(TRIM(name)))`) |
| `description` | String (`1–500`) | No | Nullable concise drink summary; serialized as `null` when unset |
| `preparationSteps` | String Array (`1–30`) | Yes | Ordered household-authored steps (`1–500` chars each); no copied third-party book prose (`conceptual-domain.md` Rule 10) |
| `preparationNotes` | String (`1–1000`) | No | Nullable optional technique, glassware, or serving notes |
| `attribution` | String (`1–200`) | No | Nullable source/attribution metadata (e.g., `"Classic"`, `"Adapted from ..."`, `"House Original"`) |
| `baseSpirit` | String (`1–50`) | No | Nullable normalized lowercase token (e.g., `"bourbon"`, `"gin"`, `"non_alcoholic"`) for discovery filtering |
| `flavorProfiles` | String Array (`0–10`) | Yes | Deduplicated, trimmed lowercase tokens (`1–40` chars each; default `[]`); GIN-indexed |
| `tags` | String Array (`0–15`) | Yes | Deduplicated, trimmed lowercase discovery tags (`1–40` chars each; default `[]`); GIN-indexed |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp (`TIMESTAMPTZ`) |
| `updatedAt` | Timestamp (UTC) | Yes | Updated on Cocktail, Recipe Item, or Photo Gallery mutation (`TIMESTAMPTZ`) |

### Recipe Item (`recipe_items`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUIDv7 | Yes | Immutable primary identifier |
| `cocktailId` | UUIDv7 | Yes | FK → `cocktails.id` (`ON DELETE CASCADE`) |
| `ingredientId` | UUIDv7 | Yes | FK → `canonical_ingredients.id` (`DOM-004`, `ON DELETE RESTRICT`) |
| `pinnedBottleId` | UUIDv7 | No | Nullable FK → `stocked_bottles.id` (`DOM-004`, `ON DELETE RESTRICT`); composite FK `(pinned_bottle_id, ingredient_id)` → `stocked_bottles(id, ingredient_id)` natively enforces bottle-to-ingredient match (`conceptual-domain.md` Rule 2) |
| `quantity` | Decimal (`NUMERIC(8,3)`) | No | Positive (`> 0`) when present; nullable only for unmeasured units (`"top"`, `"rinse"`, `"to taste"`, `"garnish"`) |
| `unit` | String (`1–32`) | Yes | Trimmed measurement unit (e.g., `"oz"`, `"ml"`, `"dash"`, `"barspoon"`, `"sprig"`, `"top"`, `"to taste"`) |
| `preparationNote` | String (`1–150`) | No | Nullable per-item note (e.g., `"freshly squeezed"`, `"expressed"`, `"muddled"`) |
| `isRequired` | Boolean | Yes | Default `true`; `true` = Required for **Makeable**, `false` = Optional (never disqualifies Makeable per `DOM-004`) |
| `displayOrder` | Integer (`>= 0`) | Yes | Deterministic display ordering within the Cocktail recipe (`0..N-1`) |

### Cocktail Photo (`cocktail_photos`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUIDv7 | Yes | Immutable primary identifier; also serves as `{photo_id}` in `ADR-003` object keys (`cocktails/{cocktail_id}/{photo_id}/{variant}.webp`) and gated media routes |
| `cocktailId` | UUIDv7 | Yes | FK → `cocktails.id` (`ON DELETE CASCADE`) |
| `isHero` | Boolean | Yes | Partial unique index `UNIQUE (cocktail_id) WHERE is_hero = true` guarantees at most one Hero Photo per Cocktail |
| `displayOrder` | Integer (`>= 0`) | Yes | Unique per Cocktail (`UNIQUE (cocktail_id, display_order)` via `DEFERRABLE INITIALLY DEFERRED` constraint). On upload (`POST`), omitted values append at `MAX + 1` (`0` if first) and explicit collisions atomically shift rows with `display_order >= requested` upward by `+1` inside the `cocktails FOR UPDATE` transaction; gallery reordering uses `PUT .../photos/order` exclusively (no single-photo `PATCH` `displayOrder` mutation). |
| `altText` | String (`1–200`) | No | Nullable accessible description (UI falls back to Cocktail `name` when `null`) |
| `mimeType` | String | Yes | Fixed `"image/webp"` (`ADR-003`; all derivatives are stripped sRGB WebP) |
| `thumbWidth` | Integer (`> 0`) | Yes | Pixel width of `thumb` derivative (`<= 640`, `ADR-003`) for layout-shift prevention (`NFR-002`) |
| `thumbHeight` | Integer (`> 0`) | Yes | Pixel height of `thumb` derivative (`<= 640`) |
| `thumbByteSize` | Integer (`> 0`) | Yes | Encoded byte size of `thumb` derivative (`<= 150 KB` target per `NFR-002`) |
| `detailWidth` | Integer (`> 0`) | Yes | Pixel width of `detail` derivative (`<= 1200`, `ADR-003`) |
| `detailHeight` | Integer (`> 0`) | Yes | Pixel height of `detail` derivative (`<= 1200`) |
| `detailByteSize` | Integer (`> 0`) | Yes | Encoded byte size of `detail` derivative (`<= 300 KB` target) |
| `displayWidth` | Integer (`> 0`) | Yes | Pixel width of `display` derivative (`<= 2048`, `ADR-003`) for Promotion Mode TVs |
| `displayHeight` | Integer (`> 0`) | Yes | Pixel height of `display` derivative (`<= 2048`) |
| `displayByteSize` | Integer (`> 0`) | Yes | Encoded byte size of `display` derivative (`<= 600 KB` target per `NFR-002`) |
| `createdAt` | Timestamp (UTC) | Yes | Immutable upload commit timestamp (`TIMESTAMPTZ`); used as tie-breaker for Hero Photo promotion |

*Derived Gallery State (not stored redundantly):* A Cocktail's gallery state is **`NoPhotos`** when `COUNT(cocktail_photos) == 0`, and **`HasPhotos`** when `COUNT(cocktail_photos) >= 1` (with exactly one row having `isHero = true`).

## Relationships & Cardinality

- `Cocktail` **1 : 1..N** `RecipeItem` — Every Cocktail owns at least one ordered Recipe Item (`ON DELETE CASCADE`). Multiple Recipe Items on the same Cocktail may reference the same Canonical Ingredient (e.g., split base or garnish float).
- `RecipeItem` **N : 1** `CanonicalIngredient` (`DOM-004`) — Required reference (`ON DELETE RESTRICT`, blocking silent deletion of referenced ingredients).
- `RecipeItem` **N : 0..1** `StockedBottle` (`DOM-004`) — Optional pinned bottle reference (`ON DELETE RESTRICT`, blocking silent deletion of pinned bottles); constrained by composite FK `(pinned_bottle_id, ingredient_id)` to belong to the Recipe Item's `CanonicalIngredient`.
- `Cocktail` **1 : 0..N** `CocktailPhoto` — Optional photo gallery (capped at `20` photos per Cocktail at household scale; `ON DELETE CASCADE`).
- `Cocktail` **1 : 0..N** `Review` (`DOM-005`) and `RetainedModerationHide` (`DOM-005`) — Cross-component reference owned by `CMP-003`; permanently deleted atomically when a Cocktail is hard-deleted (`FLW-001`, `FLW-005`, `CTR-004`).
- `Cocktail` **1 : 0..1** `PromotionOverride` (`DOM-006`) — Cross-component reference owned by `CMP-004`; removed cleanly on Cocktail hard-delete.

## Business Invariants

1. **Minimum One Recipe Item:** A persisted `Cocktail` MUST have `>= 1` `RecipeItem` at all times. Creating or replacing a Cocktail with an empty `recipeItems` array is rejected (`422 VALIDATION_ERROR`).
2. **Pinned Bottle Must Match Parent Canonical Ingredient (`conceptual-domain.md` Rule 2):** Whenever `RecipeItem.pinnedBottleId` is non-null, `StockedBottle(pinnedBottleId).ingredientId` MUST equal `RecipeItem.ingredientId`. Enforced in application validation (`422 VALIDATION_ERROR`) and backed by PostgreSQL composite FK `(pinned_bottle_id, ingredient_id) REFERENCES stocked_bottles(id, ingredient_id)`.
3. **Exactly One Hero Photo Whenever Photos Exist (`conceptual-domain.md` Rule 6):**
   - When a Cocktail has `0` photos (`NoPhotos`), `heroPhotoId` is `null`; the Cocktail remains browsable in the **Catalog Viewer** with a clean placeholder and is excluded from **Promotion Mode** (`conceptual-domain.md` Rule 8).
   - When a Cocktail has `>= 1` photos (`HasPhotos`), **exactly one** `CocktailPhoto` row MUST have `isHero = true`. PostgreSQL enforces the upper bound (`<= 1`) via `UNIQUE (cocktail_id) WHERE is_hero = true`, and every write transaction acquires `SELECT id FROM cocktails WHERE id = $1 FOR UPDATE` to serialize gallery mutations and enforce the lower bound (`>= 1`).
4. **First-Photo Auto-Hero:** Uploading a photo to a Cocktail currently in `NoPhotos` automatically sets `isHero = true` on that photo, regardless of caller input.
5. **Hero Photo Deletion Auto-Promotion (`REV-002 [D1]` Resolution):** When a **Household Co-Host** (`FLW-001`) or `write`+ **API Client** (`FLW-005`) deletes a Cocktail's current **Hero Photo** while one or more other `CocktailPhoto` rows remain in that Cocktail's gallery, the server **automatically promotes the remaining photo with the lowest `displayOrder` (tie-break by earliest `createdAt`, then `id` ASC) to `isHero = true` atomically inside the same PostgreSQL transaction** as the deletion and `media_deletion_outbox` enqueue (`ADR-003`). No caller or concurrent Promotion Mode check-in ever observes a transient `0`-hero or `2`-hero state. Deleting the **last** remaining photo transitions the Cocktail cleanly to `NoPhotos`.
6. **No Direct Un-Hero Without Replacement:** Updating the current Hero Photo with `isHero: false` is rejected (`422 VALIDATION_ERROR`). Changing the Hero Photo is performed only by setting `isHero: true` on a different photo in the same Cocktail's gallery, which atomically demotes the prior Hero Photo (`isHero = false`) before promoting the target photo inside one locked transaction.
7. **Immutable Derivatives & Outbox Cleanup (`ADR-003`):** Every `CocktailPhoto` row is committed only after all three stripped WebP derivatives (`thumb`, `detail`, `display`) exist in private object storage. Every photo deletion or Cocktail cascade deletion atomically inserts all `3` derivative keys per removed photo into `media_deletion_outbox` (`CMP-005`) before transaction commit.
8. **Gallery Cardinality Cap:** A Cocktail may hold at most `20` `CocktailPhoto` rows to bound personal-tier storage and mobile gallery payloads (`NFR-002`, `NFR-004`).
9. **Original Household Authorship & Portable Export (`conceptual-domain.md` Rule 10, `NFR-004`):** `Cocktail`, `RecipeItem`, and `CocktailPhoto` metadata contain zero user emails or ephemeral secrets and serialize deterministically into `data.json` alongside `media/cocktails/...` derivatives (`ADR-001`).
10. **Deterministic `displayOrder` Collision Handling (Zero `23505` Commit Errors):** Because `cocktail_photos` enforces `UNIQUE (cocktail_id, display_order)` (`DEFERRABLE INITIALLY DEFERRED`), all photo writes lock `cocktails` (`FOR UPDATE`). On `uploadAdditionalPhoto()` (`POST .../photos`), omitting `displayOrder` appends at `COALESCE(MAX(display_order) + 1, 0)`; supplying an explicit `displayOrder` that collides with an existing row atomically shifts existing photos with `display_order >= requested` upward by `+1` before inserting the new row. Single-photo metadata edits (`PATCH .../photos/{photoId}`) are scoped strictly to `isHero` and `altText` and reject `displayOrder`; full gallery reordering is performed exclusively via `reorderPhotos()` (`PUT .../photos/order`).

## State Machine

### Cocktail & Photo Gallery Lifecycle

```mermaid
stateDiagram-v2
    [*] --> NoPhotos : createCocktail()
    NoPhotos --> NoPhotos : updateCocktail() / replaceRecipeItems()
    NoPhotos --> HasPhotos : uploadFirstPhoto()
    HasPhotos --> HasPhotos : updateCocktail() / replaceRecipeItems()
    HasPhotos --> HasPhotos : uploadAdditionalPhoto()
    HasPhotos --> HasPhotos : setHeroPhoto() / updatePhotoMetadata() / reorderPhotos()
    HasPhotos --> HasPhotos : deleteNonHeroPhoto()
    HasPhotos --> HasPhotos : deleteHeroPhoto() [remaining >= 1, auto-promote]
    HasPhotos --> NoPhotos : deleteLastPhoto()
    NoPhotos --> [*] : deleteCocktail()
    HasPhotos --> [*] : deleteCocktail() [enqueue all photo keys]
```

## Transition Rules

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `NoPhotos` | `createCocktail()` | Valid `name` (case-insensitively unique), `>= 1` valid `RecipeItem` (each referencing an existing `CanonicalIngredient` and optional existing `StockedBottle` matching that ingredient, with `quantity > 0` or `null` strictly for `"top"`, `"rinse"`, `"to taste"`, `"garnish"`), `>= 1` `preparationSteps`. |
| `NoPhotos` | `NoPhotos` | `updateCocktail()` / `replaceRecipeItems()` | Target Cocktail exists; valid unique `name` (if changed) and `>= 1` `preparationSteps` (if replaced); when `recipeItems` is provided (`PUT` or `PATCH`), `>= 1` valid `RecipeItem`s where every `ingredientId` and non-null `pinnedBottleId` exists, `pinnedBottleId` belongs to `ingredientId` (`conceptual-domain.md` Rule 2), and `quantity` obeys the unmeasured-unit allowlist. Gallery remains in `NoPhotos`. |
| `NoPhotos` | `HasPhotos` | `uploadFirstPhoto()` | Pre-check Cocktail existence; execute `CMP-005` (`CTR-007` `processAndUploadCocktailPhoto`) **outside** any PostgreSQL transaction (`<= 10 MB`, magic bytes, pixel cap, WebP `thumb`/`detail`/`display` upload); then inside a short PostgreSQL transaction lock parent `cocktails` row (`FOR UPDATE`), verify Cocktail still exists, and insert row with `isHero = true` (forced regardless of caller input) and `displayOrder = 0` (or caller's non-negative integer), invoking best-effort R2 key rollback if the DB commit fails. |
| `HasPhotos` | `HasPhotos` | `updateCocktail()` / `replaceRecipeItems()` | Same field, uniqueness, `preparationSteps`, recipe-item existence, pinned-bottle-to-ingredient match, and `quantity`/unit guards as `NoPhotos` self-transition. Existing photo gallery and Hero Photo invariant remain untouched. |
| `HasPhotos` | `HasPhotos` | `uploadAdditionalPhoto()` | Pre-check Cocktail existence and existing photo count `< 20`; execute `CMP-005` (`CTR-007` `processAndUploadCocktailPhoto`) **outside** any PostgreSQL transaction (`<= 10 MB`, magic bytes, pixel cap, WebP `thumb`/`detail`/`display` upload); then inside a short deferred-constraint PostgreSQL transaction lock parent `cocktails` row (`FOR UPDATE`), re-verify existing photo count `< 20`, assign `MAX(display_order) + 1` if `displayOrder` omitted (else if requested `displayOrder` collides with an existing row, atomically shift rows with `display_order >= requested` upward by `+1`), atomically demote prior Hero Photo if `isHero = true` requested, and insert the new row (invoking best-effort R2 key rollback if the DB commit fails). |
| `HasPhotos` | `HasPhotos` | `setHeroPhoto(photoId)` / `updatePhotoMetadata(photoId)` | Lock parent `cocktails` row (`FOR UPDATE`); `photoId` belongs to `cocktailId`; `PATCH` updates `altText` and/or sets `isHero = true` (atomically demoting prior Hero Photo); rejects `isHero = false` on current Hero Photo and rejects `displayOrder` mutations (`422 VALIDATION_ERROR`). |
| `HasPhotos` | `HasPhotos` | `reorderPhotos(orderedIds)` | Lock parent `cocktails` row (`FOR UPDATE`); `orderedIds` is an exact permutation of all existing `photoId`s for `cocktailId`; reassign contiguous `displayOrder = 0..N-1` inside deferred-constraint tx (Hero flag preserved). |
| `HasPhotos` | `HasPhotos` | `deleteNonHeroPhoto(photoId)` | Lock parent `cocktails` row (`FOR UPDATE`); target `isHero = false`; delete row and enqueue its 3 derivative keys into `media_deletion_outbox` via `CTR-007` `enqueueMediaDeletions` in same tx. |
| `HasPhotos` | `HasPhotos` | `deleteHeroPhoto(photoId)` | **`REV-002 [D1]`:** Lock parent `cocktails` row (`FOR UPDATE`); target `isHero = true` AND remaining photo count `>= 1`; atomically delete row, enqueue its 3 derivative keys into `media_deletion_outbox`, and promote remaining photo with lowest `displayOrder` (tie-break `createdAt ASC, id ASC`) to `isHero = true`. |
| `HasPhotos` | `NoPhotos` | `deleteLastPhoto(photoId)` | Lock parent `cocktails` row (`FOR UPDATE`); remaining photo count `== 0`; delete row and enqueue its 3 derivative keys into `media_deletion_outbox`; Cocktail becomes ineligible for Promotion Mode (`NFR-003`) while remaining browsable in Catalog Viewer. |
| `NoPhotos` / `HasPhotos` | `[*]` | `deleteCocktail(cocktailId)` | Authorized Co-Host or `admin` API Token; lock `cocktails` row (`FOR UPDATE`); query authoritative `totalReviewCount` (`visible` + `hidden`) via `CTR-005` `getCocktailTotalReviewCount(tx, cocktailId)`; if `expectedReviewCount` is supplied and `totalReviewCount !== expectedReviewCount`, or if `totalReviewCount >= 1` and `confirmDeleteReviews !== true`, abort with `409 CONFIRMATION_REQUIRED` (`REV-004 [D6]`); otherwise atomically enqueue all attached photo derivative keys into `media_deletion_outbox`, cascade-delete Reviews + retained hides (`DOM-005`), Promotion overrides (`DOM-006`), Recipe Items, Photos, and Cocktail. |
