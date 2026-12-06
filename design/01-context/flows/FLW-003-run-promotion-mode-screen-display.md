---
id: FLW-003
type: flw
title: "Run Promotion Mode Screen Display"
altitude: context
status: draft
owner: "@zalmb8"
updated: 2026-12-05
links:
  parent: [SYS-001]
  involves: [ACT-001, ACT-002]
  governed_by: [NFR-001, NFR-002, NFR-003]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: FLW-000
---

# FLW-003: Run Promotion Mode Screen Display

## Trigger & Outcome
- **Trigger:** A Household Co-Host (`ACT-001`) opens the Promotion Mode route on a TV, monitor, or tablet before or during a gathering so Bar Guests (`ACT-002`) can see featured drinks around the bar.
- **Happy-Path Outcome:** The screen runs full-screen and unattended, smoothly cycling through eligible Cocktails (defaulting to currently **Makeable** Cocktails adjusted by Co-Host pin/exclude overrides), displaying each Cocktail's Hero Photo, key ingredients, average rating, rotating **High-Rater Comments** (`>= 4.0` stars with reviewer Google name & avatar), and a scannable QR code that links directly to the Cocktail or Catalog Viewer on a guest's phone.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Host as ACT-001: Household Co-Host
    participant Screen as SYS-001: Promotion Mode Display
    participant Guest as ACT-002: Bar Guest
    Host->>Screen: Open Promotion Mode route on TV/tablet
    Screen->>Screen: Fetch eligible Promotion Deck (Makeable + overrides + 4+ star comments)
    loop Every slide interval (unattended)
        Screen->>Screen: Preload next Hero Photo & render slide with QR code
        Screen-->>Guest: Show Hero Photo, rating, High-Rater Comments & QR code
    end
    loop Background refresh (<= 60s)
        Screen->>Screen: Poll latest Makeable Deck, ratings & moderated Reviews
    end
    Guest->>Screen: Scan QR code on phone (transitions to FLW-002)
```

## Data Movement & Trust Boundaries
- Promotion Mode is a read-only public display view requiring no authentication (`NFR-001`); it receives only public Cocktail metadata, Hero Photos, aggregate ratings, and non-hidden High-Rater Comments (display name + avatar only, never guest emails).
- Co-Host pin/exclude curation rules are applied server-side when assembling the Promotion Deck so the display screen stays thin and consistent across multiple TVs/tablets.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Transient Wi-Fi drop or backend timeout during background refresh | Keep rotating the last known good Promotion Deck without error popups; retry with bounded backoff until connectivity returns (`NFR-003`). |
| Cocktail in rotation has zero 4+ star comments | Render the slide cleanly with the Hero Photo, ingredients, aggregate rating (or "Be the first to rate!"), and QR code without empty comment boxes. |
| Zero Cocktails are eligible (e.g., all ingredients out of stock and nothing pinned) | Show a styled bar welcome/standby screen with the Catalog QR code rather than a blank screen or crash loop. |
| Reviewer Google avatar image fails to load | Substitute a clean initials avatar badge so the High-Rater Comment remains visually polished. |
