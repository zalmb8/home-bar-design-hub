---
id: FLW-003
type: flw
title: "Run Promotion Mode Screen Display"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  involves: [ACT-001, ACT-002]
  governed_by: [NFR-001, NFR-002, NFR-003]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: FLW-000
---

# FLW-003: Run Promotion Mode Screen Display

## Trigger & Outcome
- **Trigger:** A Household Co-Host (`ACT-001`) opens Promotion Mode on a TV, monitor, or tablet before or during a gathering—pairing the device on first use by approving a short-lived pairing code/QR from their own phone or laptop, or resuming an already-paired **Promotion Display Session** (pairing is required even if a Co-Host is signed in on that browser)—so Bar Guests (`ACT-002`) can see featured drinks around the bar.
- **Happy-Path Outcome:** The screen runs full-screen and unattended, smoothly cycling exclusively through currently **Makeable** Cocktails that have a designated **Hero Photo** (adjusted by Co-Host pin/exclude overrides from `FLW-004`, where 0-photo Cocktails are excluded and pinned Cocktails are shown first in each rotation cycle only while Makeable with a Hero Photo), displaying each Cocktail's gated Hero Photo, key ingredients, aggregate rating, rotating **High-Rater Comments** (`>= 4.0` stars with reviewer Google name & avatar), and an auto-refreshing scannable QR code embedding a short-lived **Rolling QR Token** (30–60 min TTL) that deep-links a guest's phone directly to **that specific Cocktail** (whereas the standby screen's QR code deep-links to the **Catalog Viewer**).

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Host as ACT-001: Household Co-Host
    participant Display as SYS-001: Promotion Mode Display (TV/tablet)
    participant Sys as SYS-001: Home Bar Server
    participant Guest as ACT-002: Bar Guest
    Host->>Display: Open Promotion Mode on TV/tablet
    alt Device not yet paired (or previously revoked or idle-expired)
        Display->>Sys: Request short-lived pairing code
        Sys-->>Display: Pairing code / pairing QR (zero Cocktail data)
        Host->>Sys: Approve & label display from authenticated Co-Host phone/laptop (FLW-004)
        Sys-->>Display: Issue persistent, read-only Promotion Display Session
    end
    Display->>Sys: Check in: request Promotion Deck
    Sys->>Sys: Assemble deck (Makeable + Hero Photo + overrides + 4+ star comments) & mint Rolling QR Tokens for this session
    Sys-->>Display: Promotion Deck with Rolling QR Tokens
    loop Every slide interval (unattended)
        Display->>Display: Preload next gated Hero Photo & render slide with Rolling QR Token URL
        Display-->>Guest: Show Hero Photo, rating, High-Rater Comments & auto-unlock QR code
    end
    loop Background check-in (<= 60s)
        Display->>Sys: Poll latest Promotion Deck & fresh Rolling QR Tokens
        Sys-->>Display: Updated deck (or revoked/expired: return to pairing screen)
    end
    Guest->>Sys: Scan auto-unlock QR code on phone (transitions to FLW-002)
```

## Data Movement & Trust Boundaries
- Promotion Mode is a private display view authorized only by a persistent, strictly read-only **Promotion Display Session** (`NFR-001`), never by a Guest Pass, a Co-Host session, an **API Token**, or signing into Google (`EXT-001`) on the unattended TV/tablet. Pairing is approved by an already-authenticated Household Co-Host (`ACT-001`) from their own device in `FLW-004` (or by an `admin`-scoped **API Client** in `FLW-005`), so `FLW-003` does not consume `EXT-001` directly. Reviewer avatars on slides are Home Bar-held copies served behind the same gate, so the display never contacts Google at all.
- A Promotion Display Session is scoped strictly to fetching the Promotion Deck, gated Hero Photos, aggregate ratings, non-hidden High-Rater Comments (from both Bar Guest and Household Co-Host Reviews rated `>= 4.0` stars; display name + avatar only, never guest emails), and short-lived **Rolling QR Tokens** (30–60 minute TTL) bound to the active access epoch. Physical access to a paired TV or bar tablet grants zero Co-Host admin write, Guest Access management, or Review capabilities (`NFR-001`). However, because its Rolling QR Tokens unlock 24-hour Guest Passes and survive House Code rotation, a Promotion Display Session is a trusted household device credential. Each token is bound to both the access epoch and the minting session, so revoking that display (`FLW-004` or `FLW-005`) immediately invalidates its outstanding tokens; Guest Passes already redeemed from them last until expiry or the next House Code rotation.
- Because the TV/tablet holds a Promotion Display Session independent of the Guest Access epoch, rotating the House Code in `FLW-004` (or `FLW-005`) does not interrupt Promotion Mode; the next background poll (`<= 60s`) seamlessly replaces every slide's QR code with tokens minted for the new epoch (`NFR-003`). Displays remain paired across gatherings until a Co-Host (`FLW-004`) or `admin`-scoped API Client (`FLW-005`) explicitly revokes an individual display or revokes all displays, or until a display goes 30 days without a successful check-in (`NFR-001`).
- Household pin/exclude curation rules (configured in `FLW-004` or `FLW-005`), Hero Photo presence checks, and Makeable inventory checks (driven by `FLW-001` or `FLW-005`) are applied server-side when assembling the Promotion Deck—ensuring 0-photo Cocktails are excluded and pinned Cocktails only appear while Makeable with a Hero Photo—so the display screen stays thin and consistent across multiple TVs/tablets.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Transient Wi-Fi drop or backend timeout during background refresh | Keep rotating the last known good Promotion Deck without error popups; retry with bounded backoff until connectivity returns (`NFR-003`). The 30–60 minute Rolling QR Token TTL keeps scanned QR codes working across brief hiccups. |
| Outage outlasts the cached Rolling QR Token's TTL | Keep rotating slides but replace the expired QR code with a short "Ask a host for the House Code" prompt and a subtle reconnecting indicator, so guests never scan a dead code; restore live QR codes on the next successful check-in (`NFR-003`). |
| Display has no successful check-in for 12 hours | Clear cached slides and show a standby "reconnecting" screen with zero Cocktail data; resume normal rotation on the next successful check-in, or show the pairing screen if the session was revoked or expired in the meantime (`NFR-001`, `NFR-003`). |
| Promotion Display Session is revoked by a Co-Host (or `admin`-scoped API Client), idle-expires (30 days without a successful check-in), or the display is unpaired | Every Rolling QR Token it minted is already rejected server-side; immediately stop displaying Cocktail data/QR codes and render the clean unpaired pairing code/QR screen (zero Cocktail data exposed) so a Co-Host or `admin` API Client can re-pair if desired (`NFR-001`). |
| A browser holding only a Guest Pass or Co-Host session opens the Promotion Mode URL (or an API Token calls a Promotion Mode endpoint) | Show only the unpaired pairing screen in the browser (zero Cocktail data, no Rolling QR Token minted) and reject API Token calls cleanly (`NFR-001`); a Co-Host or `admin` API Client may approve pairing to turn a browser into a display. |
| Short-lived pairing code/QR expires before Co-Host approves | Automatically generate a fresh pairing code/QR on the display screen with no error state; expired codes are rejected if submitted. |
| Cocktail in rotation has zero 4+ star comments | Render the slide cleanly with the Hero Photo, ingredients, aggregate rating (or "Be the first to rate!"), and QR code without empty comment boxes. |
| Zero Cocktails are eligible (e.g., no Cocktails are Makeable with a Hero Photo, or all eligible Cocktails are excluded) | Show a styled bar welcome/standby screen with an auto-unlock Rolling QR code deep-linking to the Catalog Viewer rather than a blank screen or crash loop. |
| Reviewer has no stored avatar copy, or it fails to load | Substitute a clean initials avatar badge so the High-Rater Comment remains visually polished. |
