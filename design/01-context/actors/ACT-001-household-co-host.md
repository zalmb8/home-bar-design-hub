---
id: ACT-001
type: act
title: "Household Co-Host"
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

# ACT-001: Household Co-Host

## Role Description
One of a small group of trusted household bartenders/owners (identified by Google-verified email addresses on a Co-Host allowlist kept in deployment configuration, via `EXT-001`) who jointly maintain the shared Home Bar catalog, ingredient stock, review quality, and party display screens.

## Primary Goals
- Persist homemade cocktails with standardized cocktail photos (no people), normalized ingredient specs, original preparation steps, and optional source/attribution metadata so favorites are never forgotten.
- Quickly flip Canonical Ingredients and individual Stocked Bottles between `In Stock` and `Out of Stock` before or during a gathering so guests only see accurate Makeable options and available brands.
- Control private Guest Access effortlessly—sharing expiring Invite Links before gatherings, letting Promotion Mode auto-unlock guests via rolling QR codes, and rotating the House Code whenever needed to immediately revoke old links and sessions.
- Pair and manage living-room TVs or bar tablets running Promotion Mode—without signing into Google on unattended screens—and control which drinks are pinned or excluded from rotation.
- Keep guest reviews fun and clean by hiding or deleting spam or inappropriate comments if needed.
- Authorize and revoke trusted household **API Clients** (such as personal AI agents, CLI scripts, or home automation) using labeled, scoped **API Tokens** without sharing Google credentials.

## Capabilities & Permissions
- **Can:**
  - Sign in via Google Identity (`EXT-001`), automatically bypassing the House Code gate across all views, and access Co-Host administrative controls; scanning a Promotion Mode Rolling QR Token or opening an Invite Link (e.g., to test a display) preserves their Co-Host session rather than downgrading it to a Guest Pass and navigates cleanly to the target view.
  - Create, edit, and delete Cocktails (normalized specs, original steps, optional source/attribution; deleting a Cocktail also permanently deletes its Reviews, after a confirmation), manage gated galleries of zero or more standardized cocktail shots, and designate the Hero Photo for each Cocktail that has photos.
  - Create, edit, categorize, and toggle `In Stock` / `Out of Stock` on Canonical Ingredients and their optional Stocked Bottles (including optional short preference/allergen notes), and optionally pin a specific Stocked Bottle on a Recipe Item.
  - Manage Guest Access: view or rotate the active **House Code** (immediately invalidating all active Guest Passes, Invite Links, and Rolling QR Tokens) and generate time-limited **Invite Links** (default 24h TTL, at most 7 days; individual links cannot be revoked, so cancelling one means rotating the House Code).
  - Configure **Promotion Mode Settings** (pin/exclude overrides and rotation defaults) and pair or revoke TV/tablet displays via persistent, read-only **Promotion Display Sessions** (individually or all-at-once) so displays survive House Code rotations without holding Co-Host admin privileges; revoking a display also invalidates every Rolling QR Token it minted, and a display that goes 30 days without checking in expires and must be re-paired.
  - Create, list, and revoke labeled, explicitly scoped **API Tokens** (`read`, `write`, or `admin`) with bounded lifetimes (individually or all-at-once) for household **API Clients** (`ACT-003`), viewing each token's label, scope, expiry, and last-used timestamp; only a Google-authenticated Co-Host browser session may manage API Tokens (`NFR-001`).
  - Moderate any Review via **soft-hide/un-hide** (suppresses the Review and keeps it hidden until un-hidden, even if the author edits it or deletes it and submits again) or **hard-delete** (permanently removes the Review and clears any hide, allowing a fresh, visible submission later), and submit/update their own Reviews on any Cocktail identically to Bar Guests (counting toward aggregate ratings and eligible as 4+ star High-Rater Comments in Promotion Mode).
- **Cannot:**
  - Create additional separate bar tenants (single-household scope).
  - Add or remove Co-Hosts from within the app (the allowlist lives in deployment configuration; a removed account loses Co-Host access as soon as the updated configuration is live).
  - Stay signed in indefinitely (Co-Host sessions have a bounded maximum lifetime per `NFR-001`).
  - Run Promotion Mode on their own Co-Host session: every display, including a Co-Host's own laptop or browser, must be paired as a Promotion Display Session (Co-Hosts can preview the Promotion Deck from `FLW-004` without a live Rolling QR Token).
  - View or export Bar Guests' raw OAuth tokens or expose guest email addresses in application responses (`NFR-001`).

## Primary Interaction Channels
- Responsive web application on phone (for quick photo uploads and stock toggles at the bar) and desktop/laptop (for bulk recipe editing).
- Smart TV browser or tablet screen when launching Promotion Mode.
