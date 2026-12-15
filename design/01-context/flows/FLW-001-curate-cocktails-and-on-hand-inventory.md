---
id: FLW-001
type: flw
title: "Curate Cocktails and On-Hand Inventory"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  involves: [ACT-001]
  consumes: [EXT-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: FLW-000
---

# FLW-001: Curate Cocktails and On-Hand Inventory

## Trigger & Outcome
- **Trigger:** A Household Co-Host (`ACT-001`) creates or edits a Cocktail (uploading standardized cocktail photos, specifying normalized Recipe Items with optional pinned Stocked Bottles, original preparation steps, optional source/attribution, and tags), manages Stocked Bottles and optional notes under a Canonical Ingredient, or toggles `In Stock` / `Out of Stock` status on a Canonical Ingredient or Stocked Bottle. *(Guest Access, Review moderation, Promotion Mode curation, display pairing, and API Token management are handled in `FLW-004`; programmatic curation by `API Clients` is handled in `FLW-005`.)*
- **Happy-Path Outcome:** The Cocktail, web-optimized gated photos, Recipe Items, Stocked Bottles, or updated On-Hand Inventory state are persisted, immediately updating derived Canonical Ingredient availability and Makeable status for the Catalog Viewer (`FLW-002`) and propagating to paired Promotion Mode displays within 60 seconds (`FLW-003`, `NFR-003`).

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Host as ACT-001: Household Co-Host
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    Host->>Sys: Open admin controls & initiate sign-in
    Sys->>Google: OAuth / OIDC authentication request
    Google-->>Sys: Verified identity claims (sub, email, name, picture)
    Sys->>Sys: Verify Google-verified email against Co-Host allowlist (deployment config)
    Sys-->>Host: Grant Co-Host session (bypasses Guest Access gate)
    Host->>Sys: Save Cocktail + upload photos + link Canonical Ingredients (optional pinned Stocked Bottle)
    Sys->>Sys: Validate & optimize photos for gated delivery; validate bottle-ingredient match; persist Cocktail & Recipe Items
    Sys-->>Host: Confirm Cocktail saved with Makeable status
    Host->>Sys: Add/edit Stocked Bottle (with optional note) or toggle In Stock / Out of Stock
    Sys->>Sys: Update On-Hand Inventory (derive parent stock if bottles exist) & recompute Makeable set
    Sys-->>Host: Confirm updated Makeable Cocktails & available bottles (propagates to Promotion Mode <= 60s)
```

## Data Movement & Trust Boundaries
- Co-Host authentication relies on server-side verification of `EXT-001` identity claims against the configured Co-Host allowlist before authorizing any write (`NFR-001`); authenticated Co-Hosts automatically bypass the Guest Access gate.
- Uploaded Cocktail photos (standardized cocktail photography, no people) cross the untrusted client boundary and must be MIME-validated, size-bounded, transformed into web-optimized variants, and stored behind gated media delivery (`NFR-001`, `NFR-002`).
- Inventory toggles and Cocktail updates recompute Makeable eligibility server-side so Catalog Viewer views reflect changes immediately on load and Promotion Mode displays pick them up within 60 seconds (`NFR-003`).
- All persisted recipe, ingredient, Stocked Bottle, inventory, and media records remain structured for clean backup/export (`NFR-004`).

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Authenticated Google account is not on the Co-Host allowlist | Reject the administrative action (`NFR-001`); if the user already holds a valid Guest Pass, leave them in standard Bar Guest role—if they signed in from the locked gate screen without a Guest Pass, keep them locked behind the Guest Access gate until they redeem a Rolling QR Token, Invite Link, or House Code. |
| Co-Host session reaches its maximum lifetime mid-edit | Prompt Google sign-in again and preserve unsaved Cocktail form fields so the Co-Host does not lose work (`NFR-001`). |
| Uploaded photo exceeds size limit or has unsupported file type | Reject upload with a clear validation message; preserve unsaved Cocktail form fields so the Co-Host does not lose work. |
| Co-Host deletes a Cocktail | Require a confirmation stating how many Reviews will be permanently deleted with it; on confirm, remove the Cocktail together with its photos and Reviews (and therefore its High-Rater Comments), and drop it from Promotion Mode on the next check-in. Slide QR codes that pointed to it fall back to the Catalog Viewer (`FLW-002`). |
| Co-Host attempts to delete a Canonical Ingredient or pinned Stocked Bottle referenced by existing Cocktails | Prevent silent broken recipes—block deletion or prompt reassignment/unpinning/removal from affected Cocktails first. |
| Co-Host deletes the last (unpinned) Stocked Bottle under a Canonical Ingredient | Revert the Canonical Ingredient to direct stock toggling, default it conservatively to `Out of Stock`, and recompute Makeable Cocktails immediately. |
| Co-Host attempts to pin a Stocked Bottle that does not belong to the Recipe Item's Canonical Ingredient | Reject save with a clear validation error; constrain the UI picker to Stocked Bottles belonging to the selected Canonical Ingredient. |
| Transient storage or database error during save | Return actionable error state without leaving orphaned partial writes or corrupted Hero Photo pointers. |
