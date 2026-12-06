# Conceptual Domain Model

The 10,000' view of the **Home Bar** problem domain: the core business concepts, how they relate, and where the domain ends. Keep this altitude technology-agnostic; component boundaries and storage choices live under `design/02-logical/`. Terms follow the [glossary](../00-foundations/glossary.md).

## Core Concepts

- **Cocktail** — A home-bar drink entry with a name, description, preparation steps/notes, discovery tags (such as base spirit and flavor profile), and one or more Cocktail Photos (including a designated Hero Photo).
- **Cocktail Photo** — An image attached to a Cocktail, ordered in a gallery with exactly one photo marked as the primary Hero Photo when photos exist.
- **Canonical Ingredient** — A shared, normalized bar ingredient (e.g., `Bourbon`, `Lime Juice`, `Simple Syrup`) assigned a category (`Spirit`, `Liqueur`, `Mixer`, `Syrup`, `Bitters`, `Garnish`, etc.) and an On-Hand Inventory status (`In Stock` or `Out of Stock`).
- **Recipe Item** — The link between a Cocktail and a Canonical Ingredient defining how much is used (quantity and unit), optional preparation notes, and whether the ingredient is **Required** or **Optional** for making the drink.
- **User Profile** — A Google-authenticated identity (`EXT-001`) storing stable subject identifier, display name, profile avatar, and whether the user is an allowlisted **Household Co-Host** (`ACT-001`) or a **Bar Guest** (`ACT-002`).
- **Review** — A Bar Guest's or Co-Host's evaluation of a specific Cocktail: a 1–5 star rating (half-stars optional), an optional text comment, timestamps, and a moderation visibility flag (visible or hidden).
- **Promotion Deck** — The curated rotation of Cocktails eligible for **Promotion Mode**: defaults to currently **Makeable** Cocktails adjusted by Co-Host pin/exclude overrides, paired with each Cocktail's aggregate rating and eligible **High-Rater Comments** (`>= 4.0` stars, non-empty, not hidden).

## Relationships

```mermaid
flowchart LR
    CoHost["Household Co-Host"] -- "curates" --> Cocktail["Cocktail"]
    CoHost -- "toggles stock on" --> Ingredient["Canonical Ingredient"]
    CoHost -- "pins / excludes in" --> PromoDeck["Promotion Deck"]
    CoHost -- "moderates" --> Review["Review"]
    Cocktail -- "has 0..N" --> Photo["Cocktail Photo"]
    Cocktail -- "composed of 1..N" --> RecipeItem["Recipe Item"]
    RecipeItem -- "references 1" --> Ingredient
    Guest["Bar Guest"] -- "authors 0..1 per Cocktail" --> Review
    Review -- "rates 1" --> Cocktail
    PromoDeck -- "selects from" --> Cocktail
    PromoDeck -- "highlights 4+ star" --> Review
```

## Domain Rules

1. **Makeable Definition:** A Cocktail is **Makeable** if and only if every **Required** Recipe Item references a Canonical Ingredient whose On-Hand Inventory state is `In Stock`. Optional Recipe Items never disqualify a Cocktail from being Makeable.
2. **Single Active Review per User per Cocktail:** Each authenticated Google account may have at most one active Review per Cocktail; submitting again updates their existing rating and comment rather than creating duplicates.
3. **Immediate Publication with Co-Host Moderation:** Newly submitted Reviews are immediately visible on the Cocktail detail page and counted toward the Cocktail's aggregate rating unless hidden or deleted by a Household Co-Host.
4. **High-Rater Comment Eligibility:** Only non-hidden Reviews with a rating of `>= 4.0` stars and non-empty comment text are eligible to appear as High-Rater Comments in Promotion Mode.
5. **Hero Photo Designation:** When a Cocktail has one or more photos, exactly one photo is designated as its Hero Photo for catalog cards and Promotion Mode slides.
6. **Single-Bar Household Scope:** All Cocktails, Canonical Ingredients, On-Hand Inventory, Reviews, and Promotion Mode settings belong to one shared household bar managed jointly by allowlisted Household Co-Hosts.
7. **Promotion Deck Eligibility:** By default, Promotion Mode cycles through currently Makeable Cocktails; Co-Host overrides may explicitly exclude specific Makeable Cocktails or pin specific featured Cocktails into the rotation.

## Boundaries

**Inside the domain:** Cocktail recipe and photo curation, canonical ingredient taxonomy, binary on-hand stock management, Makeable computation, public catalog browsing and filtering, Google-authenticated guest reviews, Co-Host review moderation, and unattended Promotion Mode display rotation with QR deep links.

**Outside the domain:** Multi-tenant bar accounts, retail/POS drink ordering, bottle-level volume tracking or automated liquor reordering, guest photo uploads, and third-party recipe scraping or social networking.
