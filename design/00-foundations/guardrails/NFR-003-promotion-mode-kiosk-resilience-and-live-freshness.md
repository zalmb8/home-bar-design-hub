---
id: NFR-003
type: nfr
title: "Promotion Mode Kiosk Resilience and Live Freshness"
altitude: foundation
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-003: Promotion Mode Kiosk Resilience and Live Freshness

## Rule Statement
Promotion Mode must operate unattended for hours on an authenticated household TV or tablet without manual reloads. It must refresh Makeable Cocktail eligibility, aggregate ratings, High-Rater Comments, and **Rolling QR Tokens** in the background while tolerating transient Wi-Fi or backend interruptions by continuing to rotate the last known good dataset cleanly.

## Scope
- Promotion Mode full-screen display route and its background data synchronization mechanism.
- Client-side slide rotation, media preloading, and error recovery behavior.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Freshness lag for inventory toggles, new Reviews, moderation, or Rolling QR Token refresh | Reflected in rotation within `<= 60 seconds` without manual refresh |
| Rolling QR Token resilience window | `30–60 minute` token TTL so displayed QR codes remain scannable across brief Wi-Fi drops while still expiring automatically after leaving the bar |
| House Code rotation continuity | Co-Host-authenticated (or kiosk-authenticated) Promotion Mode displays stay active across House Code rotations and pick up fresh Rolling QR Tokens on the next background poll |
| Transient network/API failure behavior | Continue rotating last known good slides silently; retry with bounded backoff; zero blocking error modals |
| Unattended runtime stability | Continuous operation for `>= 8 hours` without unbounded browser memory growth or frozen slide timers |
| Empty/sparse state handling | Graceful fallback display when 0 Cocktails are Makeable or a Cocktail has 0 High-Rater Comments |

## Enforcement & Verification
- Automated client/integration tests covering empty states, simulated network drop + recovery, and rotation updates after inventory or Review changes (future `VER-XXX`).
- Preload next slide's Hero Photo prior to transition to prevent flicker or blank frames.

## Exceptions
- If a display starts cold with no network connectivity and no cached data, a clean offline/retrying state may be shown until initial data loads.
