---
id: FLW-005
type: flw
title: "Access Home Bar via Programmatic API"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  involves: [ACT-003]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: FLW-000
---

# FLW-005: Access Home Bar via Programmatic API

## Trigger & Outcome
- **Trigger:** A household **API Client** (`ACT-003`—such as a personal AI agent, CLI script, Shortcut, or home-automation tool) sends a programmatic read, curation, or administrative request to Home Bar using a Co-Host-issued **API Token** (created in `FLW-004`).
- **Happy-Path Outcome:** Home Bar validates the **API Token** (active, unexpired, not revoked) and enforces its **API Token Scope** (`read`, `write`, or `admin`), updates the token's last-used timestamp, and executes the requested operation:
  - **`read`:** Returns catalog data, Makeable status, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, current Promotion Mode Settings (pin/exclude overrides and rotation defaults), visible Reviews, Aggregate Ratings, or gated Cocktail Photos without exposing guest email addresses or internal identity tokens (`NFR-001`).
  - **`write`:** Persists Cocktail and Recipe Item creations/edits, validated web-optimized Cocktail Photos (including uploads, Hero Photo updates, and photo deletions per `NFR-002`), Canonical Ingredient and Stocked Bottle creations/edits/deletions (when unreferenced/unpinned) and inventory toggles, Promotion Mode Settings updates, or newly generated expiring Invite Links—immediately updating Makeable status in the Catalog Viewer (`FLW-002`) and propagating eligible changes to paired Promotion Mode displays within 60 seconds (`FLW-003`, `NFR-003`).
  - **`admin`:** Reads hidden Reviews, lists paired Promotion Display Sessions (labels and last check-in times), views or rotates the active House Code (bumping the access epoch while leaving Co-Host sessions, paired displays, and active API Tokens intact), moderates Reviews (soft-hide, un-hide, hard-delete), deletes Cocktails (permanently removing photos and Reviews), or approves/revokes Promotion Display Sessions—propagating display/moderation changes within 60 seconds (`NFR-003`).

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Client as ACT-003: API Client
    participant Sys as SYS-001: Home Bar
    Client->>Sys: Send programmatic request with API Token
    Sys->>Sys: Verify API Token (valid, unexpired, not revoked), check scope & record last-used
    alt Scope is read (or higher) — Read Catalog, Inventory, Settings, Visible Reviews, or Photos
        Sys->>Sys: Assemble gated payload (no guest emails, hidden Reviews, displays, or House Code)
        Sys-->>Client: Return requested catalog, stock, settings, visible Reviews, or photo
    else Scope is write (or higher) — Curate Recipes, Photos, Stock, Settings, or Invite Links
        Sys->>Sys: Validate payload/photos/bottle match, persist changes & recompute Makeable set
        Sys-->>Client: Confirm mutation or return generated Invite Link (propagates to Promotion Mode <= 60s)
    else Scope is admin — Sensitive Reads, Moderation, Cocktail Delete, House Code, or Displays
        Sys->>Sys: Execute operational read or mutation (excluding API Token management, Promotion Mode & Review authorship)
        Sys-->>Client: Return operational data or confirm update (propagates to Promotion Mode <= 60s)
    end
```

## Data Movement & Trust Boundaries
- This flow does **not** consume `EXT-001` directly: `API Client` calls authenticate solely via a Co-Host-created **API Token** over encrypted transport (`NFR-001`) and never trigger interactive Google OAuth flows.
- Every request crosses an untrusted network boundary and requires server-side verification of token validity, expiry, revocation status (both in-app and deployment-level kill switch), and **API Token Scope** before reading or mutating any resource (`NFR-001`).
- Three boundaries are strictly enforced regardless of token scope (including `admin`): `API Tokens` can never create, list, or revoke API Tokens (`FLW-004` only), can never render Promotion Mode or mint Rolling QR Tokens (`FLW-003` display sessions only), and can never submit, edit, or self-delete Reviews as an author (Google `User Profile` required).
- Uploaded Cocktail Photos cross the untrusted client boundary and undergo the same MIME validation, size cap, web-optimized derivative generation, and gated storage rules as Co-Host browser uploads (`NFR-001`, `NFR-002`).
- All curated recipes, ingredients, Stocked Bottles, inventory, Promotion Mode Settings, and photos persisted via this flow remain structured for portable backup/export (`NFR-004`), while API Token credentials are excluded from exports.
- API responses never expose guest email addresses or raw OAuth tokens (`NFR-001`).

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| API Token is missing, malformed, expired, or revoked (individually, via in-app revoke-all, or via the deployment-level kill switch) | Reject the request immediately with zero data returned (`NFR-001`); a Household Co-Host must issue a fresh token in `FLW-004` and update the client configuration. |
| API Token holds insufficient scope (for example, a `read` token attempting curation, or a `read`/`write` token requesting `admin`-only operational reads such as hidden Reviews, paired displays, or the active House Code, or attempting `admin` mutations) | Reject the request cleanly without mutating state or leaking sensitive operational data (`NFR-001`). |
| Any API Token (including `admin`) attempts to create, list, or revoke API Tokens, render Promotion Mode, mint a Rolling QR Token, or submit, edit, or self-delete a Review as an author | Reject the request cleanly (`NFR-001`); those actions remain restricted to Co-Host browser sessions, paired Promotion Display Sessions, and Google-authenticated users respectively. |
| Uploaded Cocktail Photo exceeds size limit or has unsupported file type | Reject the upload with a clear validation error without modifying existing Cocktail photos (`NFR-002`). |
| Client deletes the last unpinned Stocked Bottle under a Canonical Ingredient | Revert the Canonical Ingredient to direct stock toggling, default it conservatively to `Out of Stock`, and recompute Makeable Cocktails immediately (`conceptual-domain.md` Rule 2). |
| Client deletes all photos of a Cocktail | Keep the Cocktail browsable in the Catalog Viewer with a placeholder, and exclude it from Promotion Mode until a new photo is uploaded (`conceptual-domain.md` Rules 6 & 8). |
| Client attempts to delete a Canonical Ingredient or pinned Stocked Bottle referenced by existing Cocktails, or pin a Stocked Bottle that belongs to a different Canonical Ingredient | Reject the invalid mutation to preserve recipe and Stocked Bottle consistency (`conceptual-domain.md` Rule 2). |
| `admin` client deletes a Cocktail | Permanently remove the Cocktail together with its photos and Reviews (and therefore its High-Rater Comments), dropping it from Promotion Mode on the next check-in; slide QR codes that pointed to it fall back to the Catalog Viewer (`FLW-002`). |
| `admin` client submits an expired, already-used, or mistyped display pairing code, or revokes an already-offline/revoked display | Reject invalid pairing codes cleanly with rate limiting (`NFR-001`); handle offline/duplicate display revocations idempotently so the display clears cached slides on next check-in (`NFR-001`, `NFR-003`). |
| Client exceeds rate limits or hits a transient database/storage failure | Reject with a retryable error state without leaving partial writes, inconsistent Makeable states, or partial House Code epoch increments. |
