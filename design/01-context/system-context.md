---
id: SYS-001
type: sys
title: "Home Bar System Context"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
---

# SYS-001: Home Bar System Context

## Purpose
**Home Bar** (working name) is a private, guest-gated web application hosted for a single household bar that lets trusted **Household Co-Hosts** (and authorized household **API Clients** via scoped **API Tokens**) persist the cocktails they make at home—complete with normalized ingredient specs, original preparation steps, standardized cocktail photo galleries, and current **On-Hand Inventory**—while letting invited **Bar Guests** effortlessly unlock the menu via a **Promotion Mode** QR code or invite link, browse what is **Makeable** tonight, submit ratings and comments with their Google profile, and enjoy an ambient **Promotion Mode** screen rotating the drinks that can be made tonight alongside their **High-Rater Comments**.

## System Boundaries
**In Scope:**

- **Cocktail Library Management:** Creating, editing, and organizing Cocktails with normalized Recipe Items (Canonical Ingredient, optional pinned Stocked Bottle, quantity/unit, required vs. optional flag), original Co-Host-authored preparation steps/notes (no verbatim book prose), optional source/attribution metadata, discovery tags (base spirit, flavor profile), and a gated gallery of zero or more standardized cocktail photos (no people; exactly one Hero Photo whenever any exist).
- **Canonical Ingredient Catalog, Stocked Bottles & On-Hand Inventory:** Maintaining categorized Canonical Ingredients with optional **Stocked Bottles** (brand name, binary `In Stock` / `Out of Stock` toggle, and optional short note for preferences/allergies) that dynamically compute which Cocktails are **Makeable**.
- **Private Guest Access & Photo Gating:** Search-engine-excluded guest gate (`NFR-001`) protecting all Catalog Viewer views, APIs, Reviews, and Cocktail Photos behind a 24-hour **Guest Pass** (unlocked with zero typing via Promotion Mode **Rolling QR Tokens** or expiring Co-Host **Invite Links**, or manually via a rotatable **House Code** kill switch), while authenticated Co-Hosts and valid **API Tokens** bypass the gate automatically (and paired **Promotion Display Sessions** access Promotion Mode Hero Photos and decks).
- **Guest-Gated Catalog Viewer:** Mobile-first browsing (no account required once unlocked) that defaults to **Makeable** Cocktails, supports toggling to all Cocktails (highlighting missing required ingredients or pinned bottles), displays currently in-stock **Stocked Bottles** alongside generic recipe ingredients on Cocktail detail views, and provides filtering/search by spirit, flavor profile, brand name, or keyword.
- **Guest Reviews & Moderation:** Google Sign-In (`EXT-001`) layered on top of a valid Guest Pass (or Co-Host session) for Bar Guests and Co-Hosts to submit and update one `1.0–5.0` star Review (`0.5`-star increments) and optional comment per Cocktail, showing reviewer Google name and avatar only to gated visitors; immediate publication with Co-Host soft-hide and hard-delete moderation.
- **Promotion Mode Display:** Unattended full-screen TV/tablet view authorized only via a Co-Host-paired, strictly read-only **Promotion Display Session**: the sole credential that can mint Rolling QR Tokens, persistent until individually or globally revoked (which also invalidates the tokens it minted) or 30 days without a check-in, and surviving House Code rotations without signing into Google on the display rotating currently **Makeable** Cocktails that have a Hero Photo (adjusted by Co-Host pin/exclude overrides, where pins only display while Makeable with a Hero Photo), featuring gated Hero Photos, aggregate ratings, **High-Rater Comments** (4+ star reviews with reviewer avatar & name), and an auto-refreshing scannable QR code with a short-lived **Rolling QR Token**.
- **Co-Host Administration:** Multi-admin household management gated by an allowlist of Google-verified email addresses kept in deployment configuration (checked on every Co-Host request), including House Code rotation, Invite Link generation, Promotion Display Session pairing and revocation, and **API Token** creation and revocation.
- **Programmatic API & API Client Access:** Private, token-authenticated API access for household **API Clients** (`ACT-003`—such as personal AI agents, CLI scripts, home automation, or Shortcuts) using Co-Host-created, labeled, bounded-lifetime **API Tokens** with explicit `read`, `write`, or `admin` scopes (`NFR-001`). Tokens survive House Code rotations, can be revoked individually, all-at-once in-app, or via a deployment-level kill switch, and are strictly barred from creating, listing, or revoking API Tokens, rendering Promotion Mode or minting Rolling QR Tokens, submitting Reviews as an author, or exposing guest emails.

**Out of Scope:**

- **Multi-Tenant / Public Bar Hosting:** No self-serve signup for other households, separate bar tenants, or open search-indexed public catalog.
- **Verbatim Third-Party Book Content & Recipe Scraping:** No copied book headnotes, stories, tasting prose, third-party photos, or automated recipe scraping.
- **Home Wi-Fi / IP-Based Automatic Bypass:** Access gating relies on expiring QR/invite tokens and the rotatable House Code rather than fragile residential IP/DDNS or Guest VLAN network detection.
- **Bottle Volume Depletion & Ordering:** No ounce-level volume/depletion tracking, automatic ingredient substitution graphs, or shopping-cart / POS ordering workflows.
- **Guest-Uploaded Photos or Social Feeds:** Guests submit star ratings and text comments only; no guest photo uploads, follower graphs, or threaded social discussions.
- **Native Mobile Apps:** Delivered as a responsive web application rather than iOS/Android binaries.
- **Reviewer Blocking:** No per-user review bans; Co-Hosts handle unwanted Reviews by hiding or hard-deleting them.
- **In-App Co-Host Allowlist Management:** Co-Hosts are added or removed by changing deployment configuration and restarting or redeploying, not from within the app.

## Context Diagram
```mermaid
flowchart LR
    CoHost["ACT-001: Household Co-Host"] -- "Manage cocktails, photos, stock, access, API tokens, moderation, Promotion Mode & display pairing" --> System["SYS-001: Home Bar"]
    Guest["ACT-002: Bar Guest"] -- "Auto-unlock via QR/invite/code, browse, rate & comment" --> System
    APIClient["ACT-003: API Client"] -- "Scoped programmatic reads, curation & admin via API Token" --> System
    System -- "Ambient Promotion Mode display + rolling QR" --> Guest
    System -- "OAuth / OIDC sign-in & profile (name, avatar)" --> Google["EXT-001: Google Identity Provider"]
```

## Key Actors & External Systems
- **Actors:**
  - `ACT-001` (**Household Co-Host**): Trusted household bartenders (Google-verified emails on the deployment allowlist) who curate the cocktail library, toggle On-Hand Inventory, manage Guest Access (House Code and Invite Links), create and revoke API Tokens, moderate Reviews, configure Promotion Mode Settings, and pair or revoke Promotion Mode displays.
  - `ACT-002` (**Bar Guest**): Invited friends and visitors who auto-unlock a 24-hour Guest Pass via a Promotion Mode Rolling QR Token, Invite Link, or House Code to browse the private Catalog Viewer without signing in, and sign in with Google to leave or update Reviews.
  - `ACT-003` (**API Client**): Trusted household programmatic callers (personal AI agents, CLI scripts, home automation, Shortcuts) authenticated via Co-Host-issued, scoped **API Tokens** (`read`, `write`, or `admin`).
- **External Dependencies:**
  - `EXT-001` (**Google Identity Provider**): Provides OAuth 2.0 / OpenID Connect authentication for both Household Co-Hosts and Bar Guests, supplying verified identity, display name, and profile avatar.

## Success Metrics
- A Bar Guest can scan the Promotion Mode QR code on a phone to auto-unlock with zero typing, find a **Makeable** Cocktail, sign in with Google, and submit a Review in under 60 seconds.
- Unauthenticated visitors and search crawlers see zero Cocktail recipes, Cocktail Photos, or guest Reviews, and Guest Passes expire automatically after 24 hours (or immediately upon House Code rotation).
- A Household Co-Host can toggle an ingredient or Stocked Bottle `Out of Stock` (or back `In Stock`) and see updated **Makeable** status immediately on the next Catalog Viewer load/refresh and within 60 seconds on paired Promotion Mode displays (`NFR-003`).
- Promotion Mode runs unattended across a full evening gathering (`>= 8 hours`) cycling Makeable drinks and 4+ star High-Rater Comments without manual intervention.
- Steady-state personal hosting stays within `$0–$15/month` (`NFR-004`) with full recipe and photo portability.
