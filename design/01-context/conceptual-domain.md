# Conceptual Domain Model

The 10,000' view of the **Home Bar** problem domain: the core business concepts, how they relate, and where the domain ends. Keep this altitude technology-agnostic; component boundaries and storage choices live under `design/02-logical/`. Terms follow the [glossary](../00-foundations/glossary.md).

## Core Concepts

- **Cocktail** — A home-bar drink entry with a name, short description, normalized Recipe Items, original Co-Host-authored preparation steps/notes (no copied third-party book prose), optional source/attribution metadata (e.g., `"Classic"`, `"Adapted from ..."`, `"House Original"`), discovery tags (such as base spirit and flavor profile), and one or more Cocktail Photos (including a designated Hero Photo).
- **Cocktail Photo** — A Co-Host-uploaded, standardized cocktail image (no people) attached to a Cocktail, ordered in a gallery with exactly one photo marked as the primary Hero Photo when photos exist, and gated behind Guest Access.
- **Canonical Ingredient** — A shared, normalized bar ingredient (e.g., `Vodka`, `Bourbon`, `Green Chartreuse`, `Lime Juice`, `Simple Syrup`) assigned a category (`Spirit`, `Liqueur`, `Mixer`, `Syrup`, `Bitters`, `Garnish`, etc.) and an On-Hand Inventory status (`In Stock` or `Out of Stock`, either toggled directly or derived from its Stocked Bottles).
- **Stocked Bottle** — An optional specific brand/bottle belonging to one Canonical Ingredient (e.g., `Grey Goose` and `Tito's` under `Vodka`, or `Empress 1908 Gin` under `Gin`) with its own binary `In Stock` / `Out of Stock` flag and optional short note (e.g., base grain, allergen cue, or tasting note).
- **Recipe Item** — The link between a Cocktail and a Canonical Ingredient defining how much is used (quantity and unit), optional preparation notes, whether the ingredient is **Required** or **Optional**, and an optional pinned **Stocked Bottle** when the recipe calls for a specific bottle out of that Canonical Ingredient.
- **User Profile** — A Google-authenticated identity (`EXT-001`) storing stable subject identifier, display name, profile avatar, and whether the user is an allowlisted **Household Co-Host** (`ACT-001`) or a **Bar Guest** (`ACT-002`).
- **Review** — A Bar Guest's or Co-Host's evaluation of a specific Cocktail: a 1–5 star rating (half-stars optional), an optional text comment, timestamps, and a moderation visibility flag (visible or hidden).
- **Promotion Deck** — The curated rotation of Cocktails eligible for **Promotion Mode**: defaults to currently **Makeable** Cocktails adjusted by Co-Host pin/exclude overrides, paired with each Cocktail's aggregate rating, eligible **High-Rater Comments** (`>= 4.0` stars, non-empty, not hidden), and an auto-refreshing **Rolling QR Token** (30–60 minute TTL).
- **Guest Access Policy (House Code & Epoch)** — The single active household **House Code** and monotonically increasing access epoch managed by Household Co-Hosts, used to validate manual gate entry, mint/verify expiring **Invite Links** (default 24h TTL) and Promotion Mode **Rolling QR Tokens** (30–60 min TTL), and instantly revoke all active **Guest Passes** when rotated.
- **Guest Pass** — A temporary, 24-hour `HttpOnly` browser session granted to a Bar Guest upon redeeming a valid Rolling QR Token, Invite Link, or House Code, authorizing read access to the private Catalog Viewer, APIs, and gated Cocktail Photos.

## Relationships

```mermaid
flowchart LR
    CoHost["Household Co-Host"] -- "curates" --> Cocktail["Cocktail"]
    CoHost -- "toggles stock on" --> Ingredient["Canonical Ingredient"]
    CoHost -- "manages stock of" --> Bottle["Stocked Bottle"]
    CoHost -- "pins / excludes in" --> PromoDeck["Promotion Deck"]
    CoHost -- "moderates" --> Review["Review"]
    CoHost -- "rotates / mints" --> AccessPolicy["House Code & Invite Links"]
    Cocktail -- "has 0..N" --> Photo["Cocktail Photo (Gated)"]
    Cocktail -- "composed of 1..N" --> RecipeItem["Recipe Item"]
    RecipeItem -- "references 1" --> Ingredient
    RecipeItem -. "optionally pins 0..1" .-> Bottle
    Ingredient -- "has 0..N" --> Bottle
    AccessPolicy -- "grants 24h" --> GuestPass["Guest Pass"]
    PromoDeck -- "mints rolling QR for" --> GuestPass
    Guest["Bar Guest"] -- "unlocks" --> GuestPass
    Guest -- "authors 0..1 per Cocktail" --> Review
    Review -- "rates 1" --> Cocktail
    PromoDeck -- "selects from" --> Cocktail
    PromoDeck -- "highlights 4+ star" --> Review
```

## Domain Rules

1. **Makeable Definition:** A Cocktail is **Makeable** if and only if every **Required** Recipe Item is available in On-Hand Inventory:
   - If the Recipe Item pins a specific **Stocked Bottle**, that Stocked Bottle must be `In Stock`.
   - Otherwise, its **Canonical Ingredient** must be `In Stock` (toggled directly when the Canonical Ingredient has no Stocked Bottles, or derived as `In Stock` when at least one of its Stocked Bottles is `In Stock`).
   - Optional Recipe Items never disqualify a Cocktail from being Makeable.
2. **Stocked Bottle Consistency:** Every Stocked Bottle belongs to exactly one Canonical Ingredient. When a Recipe Item pins a Stocked Bottle, that bottle must belong to the same Canonical Ingredient referenced by the Recipe Item. When a Canonical Ingredient has one or more Stocked Bottles, its `In Stock` state is strictly derived from whether at least one of its Stocked Bottles is `In Stock` (eliminating contradictory parent/child stock states).
3. **Single Active Review per User per Cocktail:** Each authenticated Google account may have at most one active Review per Cocktail; submitting again updates their existing rating and comment rather than creating duplicates.
4. **Immediate Publication with Co-Host Moderation:** Newly submitted Reviews are immediately visible on the Cocktail detail page and counted toward the Cocktail's aggregate rating unless hidden or deleted by a Household Co-Host.
5. **High-Rater Comment Eligibility:** Only non-hidden Reviews with a rating of `>= 4.0` stars and non-empty comment text are eligible to appear as High-Rater Comments in Promotion Mode.
6. **Hero Photo Designation:** When a Cocktail has one or more photos, exactly one photo is designated as its Hero Photo for catalog cards and Promotion Mode slides.
7. **Single-Bar Household Scope:** All Cocktails, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Reviews, and Promotion Mode settings belong to one shared household bar managed jointly by allowlisted Household Co-Hosts.
8. **Promotion Deck Eligibility:** By default, Promotion Mode cycles through currently Makeable Cocktails; Co-Host overrides may explicitly exclude specific Makeable Cocktails or pin specific featured Cocktails into the rotation.
9. **Private Guest-Gated Access & Automatic Expiry:** All catalog views, API payloads, Reviews, and Cocktail Photos require an active 24-hour **Guest Pass** (unlocked via Rolling QR Token, expiring Invite Link, or House Code) or an authenticated Household Co-Host session. Rotating the House Code immediately increments the access epoch and invalidates all outstanding Guest Passes and entry tokens.
10. **Normalized Original Specs & Standardized Co-Host Photography:** Cocktails are recorded as structured ingredient specs with concise, Co-Host-authored steps and optional source/attribution metadata (no verbatim third-party book prose). Cocktail Photos are Co-Host-uploaded, standardized cocktail imagery without people, and always served behind the Guest Access gate.

## Boundaries

**Inside the domain:** Cocktail recipe and standardized photo curation (normalized specs + optional attribution), canonical ingredient taxonomy with optional Stocked Bottles and short notes, binary on-hand stock management, Makeable computation (including optional pinned-bottle requirements), private guest-gated catalog browsing and photo delivery (24h Guest Pass, rolling QR tokens, expiring Invite Links, rotatable House Code, brand search, and available bottle display), Google-authenticated guest reviews, Co-Host review moderation, and unattended Promotion Mode display rotation with auto-unlocking QR deep links.

**Outside the domain:** Multi-tenant bar accounts, open search-indexed public catalogs, verbatim third-party book prose or recipe scraping, Wi-Fi/IP-based automatic network bypasses, retail/POS drink ordering, bottle-level volume/ounce depletion tracking, automated substitution graphs or liquor reordering, guest photo uploads, and social networking.
