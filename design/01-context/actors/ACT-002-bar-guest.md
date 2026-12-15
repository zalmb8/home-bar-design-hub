---
id: ACT-002
type: act
title: "Bar Guest"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: ACT-000
---

# ACT-002: Bar Guest

## Role Description
An invited friend, family member, or visitor enjoying drinks at the home bar (or opening a Co-Host Invite Link). Bar Guests unlock the private Home Bar without creating an account—receiving a 24-hour **Guest Pass** automatically by scanning a Promotion Mode **Rolling QR Token** or tapping an **Invite Link**, or by manually entering the active **House Code**—and can optionally sign in with Google (`EXT-001`) while unlocked to rate and comment on cocktails with their Google name and profile photo.

## Primary Goals
- Unlock the menu with zero typing by scanning a Promotion Mode QR code or tapping a texted Invite Link, and immediately see which cocktails are **Makeable** tonight without installing an app or logging in first.
- Filter or search cocktails by base spirit, flavor profile, brand name, or keyword, see which Stocked Bottles (and optional notes) are on hand for each cocktail's ingredients, and optionally peek at the full catalog (seeing which ingredients or pinned bottles are missing).
- Open a cocktail page to leave a quick star rating and comment—and see their own high-rated comments appear on the bar display screen while keeping their reviews private to invited guests.

## Capabilities & Permissions
- **Can:**
  - Redeem a valid Promotion Mode **Rolling QR Token**, Co-Host **Invite Link**, or manual **House Code** to receive a 24-hour **Guest Pass** (`NFR-001`).
  - Browse the gated Catalog Viewer (defaulting to Makeable Cocktails, with a toggle to view all Cocktails and missing required ingredients) without signing into Google while holding a valid Guest Pass.
  - View gated Cocktail photos, recipes, ingredients (including currently in-stock Stocked Bottles and notes), aggregate ratings, and guest Reviews while holding a valid Guest Pass.
  - Sign in via Google Identity (`EXT-001`) while holding a valid Guest Pass to submit, update, or delete their own Review (`1.0–5.0` stars in `0.5`-star increments + optional comment) for any Cocktail—whether currently Makeable or viewed via "Show All Cocktails."
- **Cannot:**
  - Access any Cocktail data, gated Cocktail Photos, or Reviews without an active Guest Pass (including after signing into Google with a non-allowlisted account from the locked gate screen, after the 24-hour Guest Pass expires, or after a House Code rotation—though an existing Google identity session may remain intact so unlocking a fresh Guest Pass seamlessly restores Review capability without repeating Google sign-in).
  - Submit or modify Reviews without both an active Guest Pass and Google authentication.
  - Upload photos (guest photo uploads are out of scope).
  - Create, edit, or delete Cocktails, photos, Canonical Ingredients, Stocked Bottles, or On-Hand Inventory.
  - Edit, hide, or delete another user's Review, or un-hide their own Review after a Household Co-Host has hidden it (editing a hidden Review keeps it `hidden`, and deleting it removes its rating and comment but not the hide, so a later Review on that Cocktail starts `hidden`).
  - Access Co-Host administrative controls, House Code rotation, API Token management, Promotion Mode curation overrides, or display pairing and revocation.
  - Open Promotion Mode or mint Rolling QR Tokens with a Guest Pass (only a paired Promotion Display Session can), so a Guest Pass cannot be renewed remotely.

## Primary Interaction Channels
- Mobile web browser (typically reached by scanning an auto-unlocking Promotion Mode QR code or tapping a shared Invite Link over cellular or Wi-Fi; manual House Code entry as fallback).
- Passive viewing of Promotion Mode on a household TV or tablet screen.
