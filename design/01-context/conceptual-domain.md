# Conceptual Domain Model

The 10,000' view of the **Home Bar** problem domain: the core business concepts, how they relate, and where the domain ends. Keep this altitude technology-agnostic; component boundaries and storage choices live under `design/02-logical/`. Terms follow the [glossary](../00-foundations/glossary.md).

## Core Concepts

- **Cocktail** — A home-bar drink entry with a name, short description, normalized Recipe Items, original Co-Host-authored preparation steps/notes (no copied third-party book prose), optional source/attribution metadata (e.g., `"Classic"`, `"Adapted from ..."`, `"House Original"`), discovery tags (such as base spirit and flavor profile), and zero or more Cocktail Photos (with exactly one designated Hero Photo whenever any exist).
- **Cocktail Photo** — A Co-Host-uploaded, standardized cocktail image (no people) attached to a Cocktail, ordered in a gallery with exactly one photo marked as the primary Hero Photo when photos exist, and gated behind Guest Access.
- **Canonical Ingredient** — A shared, normalized bar ingredient (e.g., `Vodka`, `Bourbon`, `Green Chartreuse`, `Lime Juice`, `Simple Syrup`) assigned a category (`Spirit`, `Liqueur`, `Mixer`, `Syrup`, `Bitters`, `Garnish`, etc.) and an On-Hand Inventory status (`In Stock` or `Out of Stock`, either toggled directly or derived from its Stocked Bottles).
- **Stocked Bottle** — An optional specific brand/bottle belonging to one Canonical Ingredient (e.g., `Grey Goose` and `Tito's` under `Vodka`, or `Empress 1908 Gin` under `Gin`) with its own binary `In Stock` / `Out of Stock` flag and optional short note (e.g., base grain, allergen cue, or tasting note).
- **Recipe Item** — The link between a Cocktail and a Canonical Ingredient defining how much is used (quantity and unit), optional preparation notes, whether the ingredient is **Required** or **Optional**, and an optional pinned **Stocked Bottle** when the recipe calls for a specific bottle out of that Canonical Ingredient.
- **User Profile** — A Google-authenticated identity (`EXT-001`) storing stable subject identifier, display name, and a Home Bar-held copy of their profile avatar (saved or refreshed at each sign-in and served behind Guest Access). Whether the user is a **Household Co-Host** (`ACT-001`) or a **Bar Guest** (`ACT-002`) is decided on every request by matching their Google-verified email against the Co-Host allowlist in deployment configuration; the email is held server-side only for that match and is never exposed.
- **Review** — A Bar Guest's or Household Co-Host's evaluation of any Cocktail (whether currently Makeable or not): a `1.0–5.0` star rating in `0.5`-star increments, an optional text comment, timestamps, and a moderation visibility flag (`visible` or `hidden`). Co-Hosts (or `admin`-scoped API Clients) may either soft-hide/un-hide a Review or hard-delete it permanently, and deleting a Cocktail permanently deletes all of its Reviews.
- **Promotion Deck** — The curated rotation of currently **Makeable** Cocktails that have a designated **Hero Photo** eligible for **Promotion Mode**, adjusted by Co-Host exclude overrides and pin overrides (which show pinned Cocktails first in each rotation cycle only while they remain Makeable with a Hero Photo), paired with each Cocktail's aggregate rating, eligible **High-Rater Comments** (`>= 4.0` stars, non-empty, not hidden), and an auto-refreshing **Rolling QR Token** (30–60 minute TTL) minted for the requesting Promotion Display Session.
- **Guest Access Policy (House Code & Epoch)** — The single active household **House Code** and monotonically increasing access epoch managed by Household Co-Hosts (and `admin`-scoped API Clients for viewing/rotating; `write`+ API Clients may also mint Invite Links), used to validate manual gate entry, mint/verify expiring **Invite Links** (default 24h TTL, at most 7 days) and Promotion Mode **Rolling QR Tokens** (30–60 min TTL), and instantly revoke all active **Guest Passes** when rotated.
- **Guest Pass** — A temporary, 24-hour browser session granted to a Bar Guest upon redeeming a valid Rolling QR Token, Invite Link, or House Code, authorizing read access to the private Catalog Viewer, APIs, and gated Cocktail Photos (`NFR-001`).
- **Promotion Display Session** — A persistent, strictly read-only device session (with an optional household-assigned label such as `"Living Room TV"`) established when a Household Co-Host (or `admin`-scoped API Client) approves a short-lived pairing code/QR shown on an unpaired TV or tablet; authorizes reading the Promotion Deck, gated Hero Photos, and fresh Rolling QR Tokens only (zero admin write, Guest Access management, or Review privileges). It is the only credential that can render Promotion Mode or mint Rolling QR Tokens (Guest Passes, Co-Host sessions, and API Tokens cannot), and because its tokens unlock Guest Passes it is a trusted household device credential. It operates independently of the House Code epoch and stays valid until a Co-Host (or `admin`-scoped API Client) revokes it individually or all-at-once (which also invalidates every Rolling QR Token it minted) or until it goes 30 days without a successful check-in.
- **API Token** — A labeled, bounded-lifetime programmatic credential created only by an authenticated **Household Co-Host** (`ACT-001`) via their browser session and assigned an explicit **API Token Scope** (`read`, `write`, or `admin`). Authorizes **API Client** (`ACT-003`) calls independently of the House Code epoch without interactive Google OAuth (`EXT-001`), tracks its last-used timestamp, and stays valid until it expires or is revoked (individually, all-at-once in-app, or via a deployment-level kill switch). Even at `admin` scope, an API Token cannot create, list, or revoke API Tokens, render Promotion Mode or mint Rolling QR Tokens, submit Reviews as an author, modify the Co-Host allowlist, or expose guest emails.

## Relationships

```mermaid
flowchart LR
    CoHost["Household Co-Host"] -- "curates" --> Cocktail["Cocktail"]
    CoHost -- "toggles stock on" --> Ingredient["Canonical Ingredient"]
    CoHost -- "manages stock of" --> Bottle["Stocked Bottle"]
    CoHost -- "pins / excludes in" --> PromoDeck["Promotion Deck"]
    CoHost -- "moderates" --> Review["Review"]
    CoHost -- "authors 0..1 per Cocktail" --> Review
    CoHost -- "rotates / mints" --> AccessPolicy["House Code & Invite Links"]
    CoHost -- "pairs / revokes" --> DisplaySession["Promotion Display Session"]
    CoHost -- "creates / revokes" --> APIToken["API Token"]
    APIClient["API Client"] -- "authenticates via" --> APIToken
    APIToken -- "scoped access to" --> Cocktail
    APIToken -- "scoped access to" --> Photo
    APIToken -- "scoped access to" --> Ingredient
    APIToken -- "scoped access to" --> Bottle
    APIToken -- "scoped access to" --> Review
    APIToken -- "updates settings for" --> PromoDeck
    APIToken -- "mints links / rotates" --> AccessPolicy
    APIToken -- "pairs / revokes (admin)" --> DisplaySession
    DisplaySession -- "reads" --> PromoDeck
    Cocktail -- "has 0..N" --> Photo["Cocktail Photo (Gated)"]
    Cocktail -- "composed of 1..N" --> RecipeItem["Recipe Item"]
    RecipeItem -- "references 1" --> Ingredient
    RecipeItem -. "optionally pins 0..1" .-> Bottle
    Ingredient -- "has 0..N" --> Bottle
    AccessPolicy -- "grants 24h" --> GuestPass["Guest Pass"]
    DisplaySession -- "mints rolling QR for" --> GuestPass
    Guest["Bar Guest"] -- "unlocks" --> GuestPass
    Guest -- "authors 0..1 per Cocktail" --> Review
    CoHost -- "signs in as" --> Profile["User Profile"]
    Guest -. "optionally signs in as" .-> Profile
    Review -- "authored by 1" --> Profile
    DisplaySession -- "reads Hero Photos" --> Photo
    Review -- "rates 1" --> Cocktail
    PromoDeck -- "selects from" --> Cocktail
    PromoDeck -- "highlights 4+ star" --> Review
```

## Domain Rules

1. **Makeable Definition:** A Cocktail is **Makeable** if and only if every **Required** Recipe Item is available in On-Hand Inventory:
   - If the Recipe Item pins a specific **Stocked Bottle**, that Stocked Bottle must be `In Stock`.
   - Otherwise, its **Canonical Ingredient** must be `In Stock` (toggled directly when the Canonical Ingredient has no Stocked Bottles, or derived as `In Stock` when at least one of its Stocked Bottles is `In Stock`).
   - Optional Recipe Items never disqualify a Cocktail from being Makeable.
2. **Stocked Bottle Consistency:** Every Stocked Bottle belongs to exactly one Canonical Ingredient. When a Recipe Item pins a Stocked Bottle, that bottle must belong to the same Canonical Ingredient referenced by the Recipe Item. When a Canonical Ingredient has one or more Stocked Bottles, its `In Stock` state is strictly derived from whether at least one of its Stocked Bottles is `In Stock` (eliminating contradictory parent/child stock states). If a Co-Host deletes the **last** Stocked Bottle under a Canonical Ingredient, the Canonical Ingredient reverts to direct toggling and defaults conservatively to `Out of Stock` until explicitly toggled `In Stock` or given a new Stocked Bottle.
3. **Single Active Review per User per Cocktail (Any Cocktail):** Each authenticated Google account (Bar Guest or Household Co-Host) may have at most one active Review per Cocktail—whether that Cocktail is currently **Makeable** or viewed via "Show All Cocktails." Submitting again updates their existing rating and comment in place rather than creating duplicates. A Co-Host hide is tied to the author and Cocktail rather than to the Review's content: editing a hidden Review keeps it `hidden`, and if the author deletes a hidden Review, its rating and comment are removed but the hide is retained, so any later Review from that author on that Cocktail starts `hidden` (preventing self-unhide bypasses).
4. **Immediate Publication with Co-Host Hide & Delete Moderation:** Newly submitted Reviews are immediately visible on the Cocktail detail page and counted toward the Cocktail's aggregate rating, unless a retained Co-Host hide applies (Rule 3). Household Co-Hosts have two distinct moderation actions: **Hide** (soft-hide: sets visibility to `hidden`, excluding the Review from guest views, aggregate ratings, and Promotion Mode—and keeping it hidden even if the author later edits it, or deletes it and submits again (Rule 3)—until a Co-Host explicitly un-hides it) and **Delete** (hard-delete: permanently removes the Review record and clears any retained hide, allowing the user to submit a fresh, visible Review later).
5. **High-Rater Comment Eligibility:** Only non-hidden Reviews (by either Bar Guests or Household Co-Hosts) with a rating of `>= 4.0` stars and non-empty comment text are eligible to appear as High-Rater Comments in Promotion Mode.
6. **Hero Photo Designation & Zero-Photo Cocktails:** When a Cocktail has one or more photos, exactly one photo is designated as its Hero Photo for catalog cards and Promotion Mode slides. A Cocktail with 0 photos remains browsable in the Catalog Viewer (rendered with a clean placeholder) but is excluded from Promotion Mode until a photo is added.
7. **Single-Bar Household Scope:** All Cocktails, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Reviews, and Promotion Mode settings belong to one shared household bar managed jointly by allowlisted Household Co-Hosts.
8. **Promotion Deck Eligibility:** Promotion Mode displays only currently **Makeable** Cocktails that have a designated **Hero Photo** (so the screen stays visual and never advertises drinks that cannot be poured). Co-Host overrides may exclude specific eligible Cocktails from rotation or pin specific Cocktails to be shown first in every rotation cycle—pins remain saved but only take effect while the pinned Cocktail is Makeable and has a Hero Photo (automatically dropping from Promotion Mode if a required ingredient goes `Out of Stock` or all photos are removed, and resuming once eligible again).
9. **Private Guest-Gated Access & Automatic Expiry:** All catalog views, API payloads, Reviews, and Cocktail Photos require an active 24-hour **Guest Pass** (unlocked via Rolling QR Token, expiring Invite Link, or House Code), an authenticated Household Co-Host session, a valid **API Token** (for programmatic API calls within its assigned scope), or—for Promotion Mode deck, Hero Photo, and Rolling QR Token reads only—an active **Promotion Display Session**. Rotating the House Code immediately increments the access epoch and invalidates all outstanding Guest Passes and entry tokens while keeping Co-Host sessions, paired Promotion Display Sessions, and active API Tokens intact. Promotion Mode itself, and minting Rolling QR Tokens, requires a Promotion Display Session; Guest Passes, Co-Host sessions, and API Tokens cannot open it. Promotion Display Sessions persist until explicitly revoked (individually or all-at-once) by a Household Co-Host (or `admin` API Token), which immediately invalidates every Rolling QR Token they minted, or until 30 days pass without a successful check-in. API Tokens have a bounded maximum lifetime, may only be created, listed, or revoked by a Google-authenticated Co-Host browser session (or revoked via the deployment-level kill switch), and cannot submit Reviews as an author. Full lockdown means rotating the House Code, revoking all displays, and revoking all API Tokens.
10. **Normalized Original Specs & Standardized Co-Host Photography:** Cocktails are recorded as structured ingredient specs with concise, Co-Host-authored steps and optional source/attribution metadata (no verbatim third-party book prose). Cocktail Photos are Co-Host-uploaded, standardized cocktail imagery without people, and always served behind the Guest Access gate.

## Boundaries

**Inside the domain:** Cocktail recipe and standardized photo curation (normalized specs + optional attribution), canonical ingredient taxonomy with optional Stocked Bottles and short notes, binary on-hand stock management, Makeable computation (including optional pinned-bottle requirements), private guest-gated catalog browsing and photo delivery (24h Guest Pass, rolling QR tokens, expiring Invite Links, rotatable House Code, brand search, and available bottle display), scoped programmatic API access and Co-Host API Token management, Google-authenticated guest reviews, Co-Host review moderation, and unattended Promotion Mode display rotation (authorized via Co-Host-paired, revocable read-only Promotion Display Sessions) with auto-unlocking QR deep links.

**Outside the domain:** Multi-tenant bar accounts, open search-indexed public catalogs, verbatim third-party book prose or recipe scraping, Wi-Fi/IP-based automatic network bypasses, retail/POS drink ordering, bottle-level volume/ounce depletion tracking, automated substitution graphs or liquor reordering, guest photo uploads, and social networking.
