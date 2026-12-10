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
- Persist homemade cocktails with attractive photos, structured ingredients, and clear recipes so favorites are never forgotten.
- Quickly flip Canonical Ingredients and individual Stocked Bottles between `In Stock` and `Out of Stock` before or during a gathering so guests only see accurate Makeable options and available brands.
- Launch Promotion Mode on a living-room TV or bar tablet and control which drinks are pinned or excluded from rotation.
- Keep guest reviews fun and clean by hiding or deleting spam or inappropriate comments if needed.

## Capabilities & Permissions
- **Can:**
  - Sign in via Google Identity (`EXT-001`) and access Co-Host administrative controls.
  - Create, edit, and delete Cocktails, manage multi-photo galleries, and designate each Cocktail's Hero Photo.
  - Create, edit, categorize, and toggle `In Stock` / `Out of Stock` on Canonical Ingredients and their optional Stocked Bottles (including optional short preference/allergen notes), and optionally pin a specific Stocked Bottle on a Recipe Item.
  - Configure Promotion Mode settings (pin/exclude Cocktails, adjust rotation defaults).
  - Hide or delete any Bar Guest Review for moderation, and submit/update their own Reviews like any authenticated user.
- **Cannot:**
  - Create additional separate bar tenants (single-household scope).
  - View or export Bar Guests' raw OAuth tokens or expose guest email addresses publicly (`NFR-001`).

## Primary Interaction Channels
- Responsive web application on phone (for quick photo uploads and stock toggles at the bar) and desktop/laptop (for bulk recipe editing).
- Smart TV browser or tablet screen when launching Promotion Mode.
