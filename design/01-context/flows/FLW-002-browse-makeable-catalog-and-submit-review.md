---
id: FLW-002
type: flw
title: "Browse Makeable Catalog and Submit Review"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  involves: [ACT-001, ACT-002]
  consumes: [EXT-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: FLW-000
---

# FLW-002: Browse Makeable Catalog and Submit Review

## Trigger & Outcome
- **Trigger:** An invited Bar Guest (`ACT-002`) scans an auto-unlocking Promotion Mode QR code, taps a Co-Host Invite Link, or opens the Home Bar URL directly on their phone to see what cocktails can be made and optionally rate a drink they tasted. Household Co-Hosts (`ACT-001`) browse and submit Reviews through this same flow, passing the Guest Access gate with their Co-Host session instead of a Guest Pass.
- **Happy-Path Outcome:** The guest's browser validates the **Rolling QR Token** or **Invite Link** (or accepts a manually entered **House Code**), establishes a 24-hour **Guest Pass**, and redirects cleanly (stripping any entry token from the URL) straight to the target view—specifically that Cocktail's detail page when scanning a Promotion Mode cocktail slide QR, or the **Makeable** Catalog Viewer when scanning the Promotion Mode standby QR, tapping an Invite Link, or entering the House Code. The guest views gated Cocktail photos (or a clean placeholder for 0-photo Cocktails), searches/filters by spirit, flavor profile, keyword, or brand name, inspects currently available **Stocked Bottles** (and optional notes), signs in via Google (`EXT-001`), and submits or updates their `1.0–5.0` star Review (`0.5`-star increments) and optional comment on any Cocktail (whether currently Makeable or reached via "Show All Cocktails")—immediately visible to unlocked guests with their Google display name and avatar unless moderated.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Guest as ACT-002: Bar Guest
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    Guest->>Sys: Scan Promotion Mode QR (Rolling QR Token), tap Invite Link, or enter House Code
    Sys->>Sys: Validate token/code against active access epoch & TTL
    Sys-->>Guest: Issue 24h Guest Pass session & redirect cleanly to target view
    Guest->>Sys: Load Catalog Viewer or Cocktail detail (with Guest Pass)
    Sys-->>Guest: Render Makeable Cocktails & gated thumbnails/photos (privately cached per NFR-002)
    Guest->>Sys: Filter by spirit/flavor/brand or toggle "Show All Cocktails"
    Sys-->>Guest: Display matching Cocktails (highlights missing required items)
    Guest->>Sys: Open Cocktail detail (view recipe + available Stocked Bottles & notes) & click "Rate / Review"
    Sys->>Google: OAuth / OIDC sign-in redirect
    Google-->>Sys: Verified identity (sub, name, picture)
    Sys->>Sys: Save/refresh User Profile & Home Bar copy of avatar
    Sys-->>Guest: Authenticated guest session (returns to Cocktail detail)
    Guest->>Sys: Submit 1.0–5.0 star rating (0.5 steps) + optional comment
    Sys->>Sys: Verify active Guest Pass + Google auth; upsert single Review (applying any retained Co-Host hide) & update aggregate rating
    Sys-->>Guest: Display published Review with Google name & avatar
```

## Data Movement & Trust Boundaries
- Every Catalog Viewer page, API read, and Cocktail Photo request requires a valid, unexpired 24-hour **Guest Pass** (matching the active access epoch), an authenticated Co-Host session, a valid **API Token** (for programmatic reads and photos in `FLW-005`), or—for Promotion Mode Hero Photos and decks only—a paired **Promotion Display Session** (`NFR-001`); unauthenticated visitors see only the House Code entry screen with zero Cocktail, photo, or Review data, and search-engine indexing is blocked across all routes (`NFR-001`).
- Auto-unlock endpoints validate the Rolling QR Token (30–60 min TTL) or Invite Link (24h default TTL), set the Guest Pass session, and immediately redirect to strip the entry token from the visible URL bar. If the visitor already holds an authenticated Household Co-Host session, their Co-Host session is preserved (never downgraded to a Guest Pass) and redirected cleanly to the target view.
- Review submission requires **both** a valid Guest Pass (or Co-Host session) **and** an authenticated Google session (`EXT-001`); only the reviewer's Google display name and profile avatar URL are exposed to unlocked guests (never email addresses or tokens). A Bar Guest's Google identity session is separate from their Guest Pass: if the Guest Pass expires or the House Code is rotated, all catalog reads, photos, and Review writes are blocked immediately while the Google identity session may remain intact so re-scanning a QR code restores Review capability without repeating Google sign-in (`NFR-001`).
- At each sign-in, Home Bar saves or refreshes its own copy of the reviewer's Google avatar and serves it behind Guest Access like other images, so guest phones and Promotion Mode displays never load images from Google directly (`NFR-001`).
- New, edited, hidden, or deleted Reviews reach paired Promotion Mode displays within `<= 60s` (`NFR-003`), and persisted Reviews remain part of the portable data export (`NFR-004`).
- The Review form tells the reviewer that comments rated `4.0` stars or higher may be featured, with their Google display name and avatar, on the bar's Promotion Mode display (a room-visible screen); a Co-Host can hide any Review.
- Comment text crosses from untrusted user input into gated guest display and must be safely sanitized/escaped to prevent XSS and bounded in length.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Guest scans an expired Rolling QR Token or taps an expired Invite Link | Render the friendly House Code entry screen explaining the link has expired and prompting the guest to scan the live TV QR code or enter the House Code. |
| Guest scans a valid Promotion Mode slide QR whose Cocktail just became un-Makeable | Still unlock the 24-hour Guest Pass and open that Cocktail's detail page, clearly highlighting the missing required ingredient(s) alongside a quick link back to the Makeable Catalog Viewer. |
| Guest scans a valid Promotion Mode slide QR whose Cocktail was just deleted | Still unlock the 24-hour Guest Pass and redirect cleanly to the Makeable Catalog Viewer with a brief, non-blocking notice that the Cocktail is no longer available. |
| Guest's 24-hour Guest Pass expires or House Code is rotated mid-session | Block all catalog reads, photos, and Review writes immediately (redirecting browser views to the House Code entry screen without leaking cached Cocktail data); their underlying Google identity session may remain intact so scanning the live TV QR code restores both browsing and Review capability without a second Google sign-in (`NFR-001`). |
| Non-allowlisted Bar Guest taps Co-Host Google Sign-In on the locked House Code gate screen | Keep the user locked behind the Guest Access gate with zero Cocktail, photo, or Review access and prompt them to scan a Promotion Mode QR code, tap an Invite Link, or enter the active House Code (`NFR-001`). |
| Authenticated Household Co-Host scans a Promotion Mode Rolling QR Token or opens an Invite Link | Preserve their Co-Host session (do not downgrade to a Guest Pass) and redirect cleanly to the target Cocktail or Catalog Viewer, stripping any entry token from the URL. |
| Guest enters an invalid House Code | Show a non-revealing error message and enforce per-IP rate limiting to deter brute-force attempts (`NFR-001`). |
| Guest cancels or fails Google sign-in | Return guest cleanly to the Cocktail page in read-only Guest Pass mode with a non-blocking retry option. |
| Guest submits a Review on a Cocktail they already rated | Upsert their existing Review in place (updating rating, comment, and timestamp) rather than rejecting or duplicating; if that Review is currently Co-Host-hidden, preserve its `hidden` moderation state (`NFR-001`) so guests cannot self-unhide moderated content. |
| Guest deletes their own visible Review | Remove it permanently and recompute the aggregate rating; the guest may submit a fresh Review on that Cocktail later. |
| Guest deletes their own Co-Host-hidden Review and later submits a new one on the same Cocktail | Remove the deleted Review's rating and comment but retain the Co-Host hide for that guest and Cocktail; save the new Review as `hidden` (excluded from gated views, aggregate ratings, and Promotion Mode) until a Co-Host un-hides it (`NFR-001`). |
| No Cocktails are currently Makeable | Show a friendly empty state with a one-tap button to switch to "Show All Cocktails" (guests may still browse and submit/update Reviews on un-Makeable Cocktails). |
| Co-Host (or `admin`-scoped API Client) hides or deletes a guest's Review after submission | A **hidden** (soft-hidden) Review is excluded from gated detail views, aggregate averages, and Promotion Mode slides and stays hidden even if the guest later edits it, or deletes it and submits again (until a Co-Host or `admin` API Client un-hides it); a **deleted** (hard-deleted) Review is removed permanently and any hide is cleared, allowing the guest to submit a fresh, visible Review later. |
