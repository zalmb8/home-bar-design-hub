---
id: ACT-003
type: act
title: "API Client"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: ACT-000
---

# ACT-003: API Client

## Role Description
A trusted, non-browser programmatic caller operated by the household—such as a personal AI agent, CLI script, home automation integration, or Shortcut—that interacts with Home Bar using a Co-Host-issued, labeled, explicitly scoped **API Token** without interactive Google sign-in (`EXT-001`) or a browser **Guest Pass**.

## Primary Goals
- Query the private Cocktail catalog, **Makeable** status, **On-Hand Inventory**, **Stocked Bottles**, and visible **Reviews** programmatically (for example, asking an assistant what drinks can be made tonight or checking which bottles are out of stock).
- Automate routine bar curation—bootstrapping or editing normalized Cocktail recipes, uploading standardized Cocktail Photos, managing Canonical Ingredients and Stocked Bottles, toggling `In Stock` / `Out of Stock`, adjusting Promotion Mode Settings, or generating expiring Invite Links.
- Optionally automate full Co-Host operational tasks (such as moderating Reviews, deleting Cocktails, rotating the House Code, or pairing/revoking Promotion Mode displays) when explicitly granted `admin` scope.

## Capabilities & Permissions
- **Can:**
  - With **`read` scope (and higher):** Read the Cocktail catalog, Makeable status, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, current **Promotion Mode Settings** (pin/exclude overrides and rotation defaults), visible Reviews, Aggregate Ratings, and gated Cocktail Photos (bypassing the Guest Access gate via its valid **API Token**, surviving House Code rotations).
  - With **`write` scope (and higher):** Create and edit Cocktails and normalized Recipe Items (original steps, optional source/attribution, tags), upload, manage, and delete gated Cocktail Photos (including Hero Photo designation), create, edit, delete (when unreferenced/unpinned), and toggle `In Stock` or `Out of Stock` on Canonical Ingredients and Stocked Bottles, update **Promotion Mode Settings** (pin/exclude overrides and rotation defaults), and generate time-limited **Invite Links** (within the `24h` default / `7d` max `NFR-001` bounds).
  - With **`admin` scope:** Perform sensitive reads, destructive actions, and access-control Co-Host operations—read hidden Reviews and moderate Reviews (soft-hide, un-hide, and hard-delete), delete Cocktails (permanently removing their photos and Reviews), view and rotate the active **House Code**, and list, approve pairing codes for, or revoke **Promotion Display Sessions** (individually or all-at-once).
- **Cannot:**
  - Create, list, or revoke **API Tokens**—even with `admin` scope (API Token management is restricted exclusively to Google-authenticated Household Co-Host browser sessions per `NFR-001`).
  - Read hidden Reviews, list paired Promotion Display Sessions, or view the active House Code with `read` or `write` scope (those operational reads require `admin` scope).
  - Render **Promotion Mode** or mint **Rolling QR Tokens** (exclusive to paired **Promotion Display Sessions** per `NFR-001`).
  - Create, edit, or self-delete a **Review** as an author (Reviews require a Google-authenticated **User Profile** with display name and avatar).
  - Operate beyond its assigned **API Token Scope**, continue operating after its bounded token expiry or revocation (in-app or deployment-level kill switch), modify the deployment-configuration Co-Host allowlist, or view guest email addresses or raw OAuth tokens (`NFR-001`).

## Primary Interaction Channels
- Programmatic Home Bar API (called by personal AI agents, CLI scripts, Shortcuts, or home-automation tools over HTTPS).
