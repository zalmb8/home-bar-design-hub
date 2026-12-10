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
**Home Bar** (working name) is a private, guest-gated web application hosted for a single household bar that lets trusted **Household Co-Hosts** persist the cocktails they make at home—complete with normalized ingredient specs, original preparation steps, standardized cocktail photo galleries, and current **On-Hand Inventory**—while letting invited **Bar Guests** effortlessly unlock the menu via a **Promotion Mode** QR code or invite link, browse what is **Makeable** tonight, submit ratings and comments with their Google profile, and enjoy an ambient **Promotion Mode** screen rotating top-rated drinks and **High-Rater Comments**.

## System Boundaries
**In Scope:**

- **Cocktail Library Management:** Creating, editing, and organizing Cocktails with normalized Recipe Items (Canonical Ingredient, optional pinned Stocked Bottle, quantity/unit, required vs. optional flag), original Co-Host-authored preparation steps/notes (no verbatim book prose), optional source/attribution metadata, discovery tags (base spirit, flavor profile), and a gated multi-photo gallery of standardized cocktail photos (including one Hero Photo, with no people).
- **Canonical Ingredient Catalog, Stocked Bottles & On-Hand Inventory:** Maintaining categorized Canonical Ingredients with optional **Stocked Bottles** (brand name, binary `In Stock` / `Out of Stock` toggle, and optional short note for preferences/allergies) that dynamically compute which Cocktails are **Makeable**.
- **Private Guest Access & Photo Gating:** Non-indexed (`noindex`) guest gate protecting all Catalog Viewer views, APIs, Reviews, and Cocktail Photos behind a 24-hour `HttpOnly` **Guest Pass** (unlocked with zero typing via Promotion Mode **Rolling QR Tokens** or expiring Co-Host **Invite Links**, or manually via a rotatable **House Code** kill switch), while authenticated Co-Hosts bypass the gate automatically.
- **Guest-Gated Catalog Viewer:** Mobile-first browsing (no account required once unlocked) that defaults to **Makeable** Cocktails, supports toggling to all Cocktails (highlighting missing required ingredients or pinned bottles), displays currently in-stock **Stocked Bottles** alongside generic recipe ingredients on Cocktail detail views, and provides filtering/search by spirit, flavor profile, brand name, or keyword.
- **Guest Reviews & Moderation:** Google Sign-In (`EXT-001`) layered on top of a valid Guest Pass (or Co-Host session) for Bar Guests to submit and update one 1–5 star Review (half-stars optional) and optional comment per Cocktail, showing reviewer Google name and avatar only to gated visitors; immediate publication with Co-Host hide/delete moderation.
- **Promotion Mode Display:** Unattended full-screen TV/tablet view (authenticated as Co-Host/kiosk so it survives House Code rotations) rotating eligible Cocktails (defaulting to **Makeable** with optional Co-Host pin/exclude overrides), featuring gated Hero Photos, aggregate ratings, **High-Rater Comments** (4+ star reviews with reviewer avatar & name), and an auto-refreshing scannable QR code with a short-lived **Rolling QR Token**.
- **Co-Host Administration:** Multi-admin household management gated by an allowlist of Google accounts, including House Code rotation and Invite Link generation.

**Out of Scope:**

- **Multi-Tenant / Public Bar Hosting:** No self-serve signup for other households, separate bar tenants, or open search-indexed public catalog.
- **Verbatim Third-Party Book Content & Recipe Scraping:** No copied book headnotes, stories, tasting prose, third-party photos, or automated recipe scraping.
- **Home Wi-Fi / IP-Based Automatic Bypass:** Access gating relies on expiring QR/invite tokens and the rotatable House Code rather than fragile residential IP/DDNS or Guest VLAN network detection.
- **Bottle Volume Depletion & Ordering:** No ounce-level volume/depletion tracking, automatic ingredient substitution graphs, or shopping-cart / POS ordering workflows.
- **Guest-Uploaded Photos or Social Feeds:** Guests submit star ratings and text comments only; no guest photo uploads, follower graphs, or threaded social discussions.
- **Native Mobile Apps:** Delivered as a responsive web application rather than iOS/Android binaries.

## Context Diagram
```mermaid
flowchart LR
    CoHost["ACT-001: Household Co-Host"] -- "Manage cocktails, photos, stock, access, moderation" --> System["SYS-001: Home Bar"]
    Guest["ACT-002: Bar Guest"] -- "Auto-unlock via QR/invite/code, browse, rate & comment" --> System
    System -- "Ambient Promotion Mode display + rolling QR" --> Guest
    System -- "OAuth / OIDC sign-in & profile (name, avatar)" --> Google["EXT-001: Google Identity Provider"]
```

## Key Actors & External Systems
- **Actors:**
  - `ACT-001` (**Household Co-Host**): Trusted household bartenders (allowlisted Google accounts) who curate the cocktail library, toggle On-Hand Inventory, manage Guest Access (House Code and Invite Links), moderate Reviews, and configure Promotion Mode overrides.
  - `ACT-002` (**Bar Guest**): Invited friends and visitors who auto-unlock a 24-hour Guest Pass via a Promotion Mode Rolling QR Token, Invite Link, or House Code to browse the private Catalog Viewer without signing in, and sign in with Google to leave or update Reviews.
- **External Dependencies:**
  - `EXT-001` (**Google Identity Provider**): Provides OAuth 2.0 / OpenID Connect authentication for both Household Co-Hosts and Bar Guests, supplying verified identity, display name, and profile avatar.

## Success Metrics
- A Bar Guest can scan the Promotion Mode QR code on a phone to auto-unlock with zero typing, find a **Makeable** Cocktail, sign in with Google, and submit a Review in under 60 seconds.
- Unauthenticated visitors and search crawlers see zero Cocktail recipes, Cocktail Photos, or guest Reviews, and Guest Passes expire automatically after 24 hours (or immediately upon House Code rotation).
- A Household Co-Host can toggle an ingredient `Out of Stock` (or back `In Stock`) and see the Catalog Viewer and Promotion Mode reflect updated **Makeable** status within 60 seconds.
- Promotion Mode runs unattended across a full evening gathering (`>= 8 hours`) cycling Makeable drinks and 4+ star High-Rater Comments without manual intervention.
- Steady-state personal hosting stays within `$0–$15/month` (`NFR-004`) with full recipe and photo portability.
