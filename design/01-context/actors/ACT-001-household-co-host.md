---
id: ACT-001
type: act
title: "Household Co-Host"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  parent: [SYS-001]
  governed_by: [NFR-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: ACT-000
---

# ACT-001: Household Co-Host

## Role Description
One of a small group of trusted household bartenders/owners (identified by an allowlist of Google accounts via `EXT-001`) who jointly maintain the shared Home Bar catalog, ingredient stock, review quality, and party display screens.

## Primary Goals
- Persist homemade cocktails with standardized cocktail photos (no people), normalized ingredient specs, original preparation steps, and optional source/attribution metadata so favorites are never forgotten.
- Quickly flip Canonical Ingredients and individual Stocked Bottles between `In Stock` and `Out of Stock` before or during a gathering so guests only see accurate Makeable options and available brands.
- Control private Guest Access effortlessly—sharing expiring Invite Links before gatherings, letting Promotion Mode auto-unlock guests via rolling QR codes, and rotating the House Code whenever needed to immediately revoke old links and sessions.
- Launch Promotion Mode on a living-room TV or bar tablet and control which drinks are pinned or excluded from rotation.
- Keep guest reviews fun and clean by hiding or deleting spam or inappropriate comments if needed.

## Capabilities & Permissions
- **Can:**
  - Sign in via Google Identity (`EXT-001`), automatically bypassing the House Code gate across all views, and access Co-Host administrative controls.
  - Create, edit, and delete Cocktails (normalized specs, original steps, optional source/attribution), manage gated multi-photo galleries of standardized cocktail shots, and designate each Cocktail's Hero Photo.
  - Create, edit, categorize, and toggle `In Stock` / `Out of Stock` on Canonical Ingredients and their optional Stocked Bottles (including optional short preference/allergen notes), and optionally pin a specific Stocked Bottle on a Recipe Item.
  - Manage Guest Access: view or rotate the active **House Code** (immediately invalidating all active Guest Passes, Invite Links, and Rolling QR Tokens) and generate time-limited **Invite Links** (default 24h TTL).
  - Configure Promotion Mode settings (pin/exclude Cocktails, adjust rotation defaults) and authenticate TV/tablet displays so they survive House Code rotations.
  - Hide or delete any Bar Guest Review for moderation, and submit/update their own Reviews like any authenticated user.
- **Cannot:**
  - Create additional separate bar tenants (single-household scope).
  - View or export Bar Guests' raw OAuth tokens or expose guest email addresses in application responses (`NFR-001`).

## Primary Interaction Channels
- Responsive web application on phone (for quick photo uploads and stock toggles at the bar) and desktop/laptop (for bulk recipe editing).
- Smart TV browser or tablet screen when launching Promotion Mode.
