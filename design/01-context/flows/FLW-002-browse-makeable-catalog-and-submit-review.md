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
- **Trigger:** An invited Bar Guest (`ACT-002`) scans an auto-unlocking Promotion Mode QR code, taps a Co-Host Invite Link, or opens the Home Bar URL directly on their phone to see what cocktails can be made and optionally rate a drink they tasted.
- **Happy-Path Outcome:** The guest's browser validates the **Rolling QR Token** or **Invite Link** (or accepts a manually entered **House Code**), sets a 24-hour `HttpOnly` **Guest Pass** cookie, and redirects cleanly (stripping any entry token from the URL) straight to the target Cocktail or **Makeable** Catalog Viewer. The guest views gated Cocktail photos, searches/filters by spirit, flavor profile, or in-stock brand name, inspects currently available **Stocked Bottles** (and optional notes), signs in via Google (`EXT-001`), and submits or updates their 1–5 star Review and optional comment—immediately visible to unlocked guests with their Google display name and avatar.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Guest as ACT-002: Bar Guest
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    Guest->>Sys: Scan Promotion Mode QR (Rolling QR Token), tap Invite Link, or enter House Code
    Sys->>Sys: Validate token/code against active access epoch & TTL
    Sys-->>Guest: Set 24h HttpOnly Guest Pass cookie & redirect cleanly to target view
    Guest->>Sys: Load Catalog Viewer or Cocktail detail (with Guest Pass cookie)
    Sys-->>Guest: Render Makeable Cocktails & gated thumbnails/photos (Cache-Control: private)
    Guest->>Sys: Filter by spirit/flavor/brand or toggle "Show All Cocktails"
    Sys-->>Guest: Display matching Cocktails (highlighting missing required ingredients or pinned bottles)
    Guest->>Sys: Open Cocktail detail (view recipe + available Stocked Bottles & notes) & click "Rate / Review"
    Sys->>Google: OAuth / OIDC sign-in redirect
    Google-->>Sys: Verified identity (sub, name, picture)
    Sys-->>Guest: Authenticated guest session (returns to Cocktail detail)
    Guest->>Sys: Submit 1-5 star rating + optional comment
    Sys->>Sys: Verify active Guest Pass + Google auth; upsert single Review & update aggregate rating
    Sys-->>Guest: Display published Review with Google name & avatar
```

## Data Movement & Trust Boundaries
- Every Catalog Viewer page, API read, and Cocktail Photo request requires a valid, unexpired **Guest Pass** (24-hour `HttpOnly` cookie matching the active access epoch) or an authenticated Co-Host session (`NFR-001`); unauthenticated visitors see only the House Code entry screen with zero Cocktail, photo, or Review data, and all routes send `X-Robots-Tag: noindex, nofollow`.
- Auto-unlock endpoints validate the Rolling QR Token (30–60 min TTL) or Invite Link (24h default TTL), set the `HttpOnly` Guest Pass cookie, and immediately redirect to strip the entry token from the visible URL bar.
- Review submission requires **both** a valid Guest Pass (or Co-Host session) **and** an authenticated Google session (`EXT-001`); only the reviewer's Google display name and profile avatar URL are exposed to unlocked guests (never email addresses or tokens).
- Comment text crosses from untrusted user input into gated guest display and must be safely sanitized/escaped to prevent XSS and bounded in length.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Guest scans an expired Rolling QR Token or taps an expired Invite Link | Render the friendly House Code entry screen explaining the link has expired and prompting the guest to scan the live TV QR code or enter the House Code. |
| Guest's 24-hour Guest Pass expires or House Code is rotated mid-session | Redirect HTML requests to the House Code entry screen (and return `401` on API/media calls) without leaking cached Cocktail data; scanning the TV QR code immediately restores access. |
| Guest enters an invalid House Code | Show a non-revealing error message and enforce per-IP rate limiting to deter brute-force attempts (`NFR-001`). |
| Guest cancels or fails Google sign-in | Return guest cleanly to the Cocktail page in read-only Guest Pass mode with a non-blocking retry option. |
| Guest submits a Review on a Cocktail they already rated | Upsert their existing Review in place (updating rating, comment, and timestamp) rather than rejecting or duplicating. |
| No Cocktails are currently Makeable | Show a friendly empty state with a one-tap button to switch to "Show All Cocktails". |
| Co-Host hides a guest's Review after submission | Review is excluded from gated detail views, aggregate averages, and Promotion Mode slides without breaking the guest's browsing session. |
