---
id: SYS-001
type: sys
title: "Home Bar System Context"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
---

# SYS-001: Home Bar System Context

## Purpose
**Home Bar** (working name) is a publicly hosted web application for a single household bar that lets trusted **Household Co-Hosts** persist the cocktails they make at home—complete with multi-photo galleries, structured ingredients, preparation recipes, and current **On-Hand Inventory**—while letting **Bar Guests** easily browse what is **Makeable** tonight, submit ratings and comments with their Google profile, and enjoy an ambient **Promotion Mode** screen rotating top-rated drinks and **High-Rater Comments**.

## System Boundaries
**In Scope:**

- **Cocktail Library Management:** Creating, editing, and organizing Cocktails with a multi-photo gallery (including one Hero Photo), structured Recipe Items (Canonical Ingredient, optional pinned Stocked Bottle, quantity/unit, required vs. optional flag), free-form preparation steps/notes, and discovery tags (base spirit, flavor profile).
- **Canonical Ingredient Catalog, Stocked Bottles & On-Hand Inventory:** Maintaining categorized Canonical Ingredients with optional **Stocked Bottles** (brand name, binary `In Stock` / `Out of Stock` toggle, and optional short note for preferences/allergies) that dynamically compute which Cocktails are **Makeable**.
- **Public Catalog Viewer:** Mobile-first, no-login browsing that defaults to **Makeable** Cocktails, supports toggling to all Cocktails (highlighting missing required ingredients or pinned bottles), displays currently in-stock **Stocked Bottles** alongside generic recipe ingredients on Cocktail detail views, and provides filtering/search by spirit, flavor profile, brand name, or keyword.
- **Guest Reviews & Moderation:** Google Sign-In (`EXT-001`) for Bar Guests to submit and update one 1–5 star Review (half-stars optional) and optional comment per Cocktail, showing reviewer Google name and avatar; immediate publication with Co-Host hide/delete moderation.
- **Promotion Mode Display:** Unattended full-screen TV/tablet view rotating eligible Cocktails (defaulting to **Makeable** with optional Co-Host pin/exclude overrides), featuring Hero Photos, aggregate ratings, **High-Rater Comments** (4+ star reviews with reviewer avatar & name), and a scannable QR code to open the catalog or rate on a phone.
- **Co-Host Administration:** Multi-admin household management gated by an allowlist of Google accounts.

**Out of Scope:**

- **Multi-Tenant / Public Bar Hosting:** No self-serve signup for other households or separate bar tenants.
- **Bottle Volume Depletion & Ordering:** No ounce-level volume/depletion tracking, automatic ingredient substitution graphs, or shopping-cart / POS ordering workflows.
- **Guest-Uploaded Photos or Social Feeds:** Guests submit star ratings and text comments only; no guest photo uploads, follower graphs, or threaded social discussions.
- **Native Mobile Apps:** Delivered as a responsive web application rather than iOS/Android binaries.

## Context Diagram
```mermaid
flowchart LR
    CoHost["ACT-001: Household Co-Host"] -- "Manage cocktails, photos, stock, moderation" --> System["SYS-001: Home Bar"]
    Guest["ACT-002: Bar Guest"] -- "Browse catalog, scan QR, rate & comment" --> System
    System -- "Ambient Promotion Mode display" --> Guest
    System -- "OAuth / OIDC sign-in & profile (name, avatar)" --> Google["EXT-001: Google Identity Provider"]
```

## Key Actors & External Systems
- **Actors:**
  - `ACT-001` (**Household Co-Host**): Trusted household bartenders (allowlisted Google accounts) who curate the cocktail library, toggle On-Hand Inventory, moderate Reviews, and configure Promotion Mode overrides.
  - `ACT-002` (**Bar Guest**): Friends and visitors who browse the Catalog Viewer or view Promotion Mode without signing in, and sign in with Google to leave or update Reviews.
- **External Dependencies:**
  - `EXT-001` (**Google Identity Provider**): Provides OAuth 2.0 / OpenID Connect authentication for both Household Co-Hosts and Bar Guests, supplying verified identity, display name, and profile avatar.

## Success Metrics
- A Bar Guest can scan the Promotion Mode QR code on a phone, find a **Makeable** Cocktail, sign in with Google, and submit a Review in under 60 seconds.
- A Household Co-Host can toggle an ingredient `Out of Stock` (or back `In Stock`) and see the Catalog Viewer and Promotion Mode reflect updated **Makeable** status within 60 seconds.
- Promotion Mode runs unattended across a full evening gathering (`>= 8 hours`) cycling Makeable drinks and 4+ star High-Rater Comments without manual intervention.
- Steady-state personal hosting stays within `$0–$15/month` (`NFR-004`) with full recipe and photo portability.
