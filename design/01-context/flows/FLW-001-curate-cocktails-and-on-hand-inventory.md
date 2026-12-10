---
id: FLW-001
type: flw
title: "Curate Cocktails and On-Hand Inventory"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  parent: [SYS-001]
  involves: [ACT-001]
  consumes: [EXT-001]
  governed_by: [NFR-001, NFR-002, NFR-004]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: FLW-000
---

# FLW-001: Curate Cocktails and On-Hand Inventory

## Trigger & Outcome
- **Trigger:** A Household Co-Host (`ACT-001`) creates/edits a Cocktail (uploading photos, specifying structured Recipe Items with optional pinned Stocked Bottles, steps, and tags), manages Stocked Bottles and optional notes under a Canonical Ingredient, toggles `In Stock` / `Out of Stock` status on a Canonical Ingredient or Stocked Bottle, or moderates a guest Review.
- **Happy-Path Outcome:** The Cocktail, optimized photos, Recipe Items, Stocked Bottles, or updated inventory state are persisted; derived Canonical Ingredient availability and Makeable eligibility across the Catalog Viewer and Promotion Mode update automatically without manual recalculation.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Host as ACT-001: Household Co-Host
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    Host->>Sys: Open admin controls & initiate sign-in
    Sys->>Google: OAuth / OIDC authentication request
    Google-->>Sys: Verified identity claims (sub, email, name, picture)
    Sys->>Sys: Verify email against Co-Host allowlist
    Sys-->>Host: Grant Co-Host session
    Host->>Sys: Save Cocktail + upload photos + link Canonical Ingredients (optional pinned Stocked Bottle)
    Sys->>Sys: Validate & optimize photos; validate bottle-ingredient match; persist Cocktail & Recipe Items
    Sys-->>Host: Confirm Cocktail saved with Makeable status
    Host->>Sys: Add/edit Stocked Bottle (with optional note) or toggle In Stock / Out of Stock
    Sys->>Sys: Update On-Hand Inventory (derive parent stock if bottles exist) & recompute Makeable set
    Sys-->>Host: Confirm updated Makeable Cocktails & available bottles
```

## Data Movement & Trust Boundaries
- Co-Host authentication relies on server-side verification of `EXT-001` identity claims against the configured Co-Host allowlist before authorizing any write (`NFR-001`).
- Uploaded Cocktail photos cross the untrusted client boundary and must be MIME-validated, size-bounded, and transformed into web-optimized variants before public delivery (`NFR-002`).
- All persisted recipe and media records remain structured for clean backup/export (`NFR-004`).

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Authenticated Google account is not on the Co-Host allowlist | Reject administrative request with `403 Forbidden`; leave user in standard Bar Guest role. |
| Uploaded photo exceeds size limit or has unsupported file type | Reject upload with a clear validation message; preserve unsaved Cocktail form fields so the Co-Host does not lose work. |
| Co-Host attempts to delete a Canonical Ingredient or pinned Stocked Bottle referenced by existing Cocktails | Prevent silent broken recipes—block deletion or prompt reassignment/unpinning/removal from affected Cocktails first. |
| Co-Host attempts to pin a Stocked Bottle that does not belong to the Recipe Item's Canonical Ingredient | Reject save with a clear validation error; constrain the UI picker to Stocked Bottles belonging to the selected Canonical Ingredient. |
| Transient storage or database error during save | Return actionable error state without leaving orphaned partial writes or corrupted Hero Photo pointers. |
