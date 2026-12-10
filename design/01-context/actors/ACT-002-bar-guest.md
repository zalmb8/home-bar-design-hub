---
id: ACT-002
type: act
title: "Bar Guest"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: ACT-000
---

# ACT-002: Bar Guest

## Role Description
A friend, family member, or visitor enjoying drinks at the home bar (or browsing the shared link remotely). Bar Guests can explore the catalog and watch Promotion Mode without creating an account, and can optionally sign in with Google (`EXT-001`) to rate and comment on cocktails with their Google name and profile photo.

## Primary Goals
- Immediately see which cocktails are **Makeable** tonight without having to install an app or log in first.
- Filter or search cocktails by base spirit, flavor profile, brand name, or keyword, see which Stocked Bottles (and optional notes) are on hand for each cocktail's ingredients, and optionally peek at the full catalog (seeing which ingredients or pinned bottles are missing).
- Scan a QR code from Promotion Mode or open a cocktail page to leave a quick star rating and comment—and see their own high-rated comments appear on the bar display screen.

## Capabilities & Permissions
- **Can:**
  - Browse the public Catalog Viewer (defaulting to Makeable Cocktails, with a toggle to view all Cocktails and missing required ingredients) without logging in.
  - View Cocktail photos, recipes, ingredients (including currently in-stock Stocked Bottles and notes), aggregate ratings, and public Reviews without logging in.
  - View Promotion Mode display screens.
  - Sign in via Google Identity (`EXT-001`) to submit, update, or delete their own Review (1–5 stars + optional comment) for any Cocktail.
- **Cannot:**
  - Create, edit, or delete Cocktails, photos, Canonical Ingredients, Stocked Bottles, or On-Hand Inventory.
  - Edit, hide, or delete another user's Review.
  - Access Co-Host administrative controls or Promotion Mode curation overrides.

## Primary Interaction Channels
- Mobile web browser (typically reached by scanning a QR code on Promotion Mode or opening a shared URL over cellular or Wi-Fi).
- Passive viewing of Promotion Mode on a household TV or tablet screen.
