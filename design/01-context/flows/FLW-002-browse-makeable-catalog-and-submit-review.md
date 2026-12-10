---
id: FLW-002
type: flw
title: "Browse Makeable Catalog and Submit Review"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  parent: [SYS-001]
  involves: [ACT-002]
  consumes: [EXT-001]
  governed_by: [NFR-001, NFR-002]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: FLW-000
---

# FLW-002: Browse Makeable Catalog and Submit Review

## Trigger & Outcome
- **Trigger:** A Bar Guest (`ACT-002`) opens the Home Bar URL or scans a Promotion Mode QR code on their phone to see what cocktails can be made and optionally rate a drink they tasted.
- **Happy-Path Outcome:** The guest immediately sees **Makeable** Cocktails (with optional toggle to view all Cocktails and missing required ingredients or pinned bottles), searches/filters by spirit, flavor profile, or in-stock brand name, opens a Cocktail's recipe to view photos and currently available **Stocked Bottles** (and optional notes) for each ingredient, signs in via Google (`EXT-001`), and submits or updates their 1–5 star Review and optional comment—immediately visible with their Google display name and avatar.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Guest as ACT-002: Bar Guest
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    Guest->>Sys: Open Catalog Viewer or scan Cocktail QR code
    Sys-->>Guest: Render Makeable Cocktails (optimized thumbnails, ratings, filters)
    Guest->>Sys: Filter by spirit/flavor/brand or toggle "Show All Cocktails"
    Sys-->>Guest: Display matching Cocktails (highlighting missing required ingredients or pinned bottles)
    Guest->>Sys: Open Cocktail detail (view recipe + available Stocked Bottles & notes) & click "Rate / Review"
    Sys->>Google: OAuth / OIDC sign-in redirect
    Google-->>Sys: Verified identity (sub, name, picture)
    Sys-->>Guest: Authenticated guest session (returns to Cocktail detail)
    Guest->>Sys: Submit 1-5 star rating + optional comment
    Sys->>Sys: Upsert single Review per user/Cocktail & update aggregate rating
    Sys-->>Guest: Display published Review with Google name & avatar
```

## Data Movement & Trust Boundaries
- Catalog browsing and Cocktail detail reads cross no authentication boundary and return only public Cocktail, ingredient/Stocked Bottle availability, and non-hidden Review data (`NFR-001`).
- Review submission requires an authenticated Google session (`EXT-001`); only the reviewer's Google display name and profile avatar URL are exposed publicly (never email addresses or tokens).
- Comment text crosses from untrusted user input into public display and must be safely sanitized/escaped to prevent XSS and bounded in length.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Guest cancels or fails Google sign-in | Return guest cleanly to the Cocktail page in read-only mode with a non-blocking retry option. |
| Guest submits a Review on a Cocktail they already rated | Upsert their existing Review in place (updating rating, comment, and timestamp) rather than rejecting or duplicating. |
| No Cocktails are currently Makeable | Show a friendly empty state with a one-tap button to switch to "Show All Cocktails". |
| Co-Host hides a guest's Review after submission | Review is excluded from public detail views, aggregate averages, and Promotion Mode slides without breaking the guest's browsing session. |
