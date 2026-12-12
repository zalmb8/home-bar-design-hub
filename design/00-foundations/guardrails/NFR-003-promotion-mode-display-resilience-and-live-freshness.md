---
id: NFR-003
type: nfr
title: "Promotion Mode Display Resilience and Live Freshness"
altitude: foundation
status: active
owner: "@zalmb8"
updated: 2026-12-12
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-003: Promotion Mode Display Resilience and Live Freshness

## Rule Statement
Promotion Mode must operate unattended for hours on a paired household TV or tablet (authorized via a persistent, read-only **Promotion Display Session**) without manual reloads. It must refresh Makeable Cocktail eligibility, Co-Host pin/exclude overrides, aggregate ratings, High-Rater Comments, and **Rolling QR Tokens** in the background while tolerating transient Wi-Fi or backend interruptions by continuing to rotate the last known good dataset cleanly (while still immediately clearing cached slides if the Promotion Display Session is explicitly revoked or idle-expires per `NFR-001`). During a longer outage, the display must never show an expired QR code, and it must stop showing cached Cocktail data after 12 hours without a successful check-in.

## Scope
- Promotion Mode full-screen display route and its background data synchronization mechanism.
- Client-side slide rotation, media preloading, and error recovery behavior.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Freshness lag for inventory toggles, Co-Host pin/exclude overrides, new Reviews, moderation, or Rolling QR Token refresh | Reflected in rotation within `<= 60 seconds` without manual refresh |
| Rolling QR Token resilience window | `30–60 minute` token TTL so displayed QR codes remain scannable across brief Wi-Fi drops while still expiring automatically after leaving the bar |
| House Code rotation continuity | Paired Promotion Mode displays holding an active **Promotion Display Session** stay active across House Code rotations and pick up fresh Rolling QR Tokens on the next background poll |
| Transient network/API failure vs. revoked display session | On transient network or `5xx` errors, continue rotating last known good slides silently and retry with bounded backoff (zero blocking error modals); on a revoked or idle-expired Promotion Display Session (`401`/`403`), immediately clear cached slides and return to the unpaired pairing screen (`NFR-001`) |
| Expired cached Rolling QR Token during an outage | `0` expired QR codes shown: once the cached token expires, replace the QR code with a short House Code prompt (for example, "Ask a host for the House Code") and a subtle reconnecting indicator while slides keep rotating |
| Maximum offline display of cached content | After `12 hours` without a successful check-in, clear cached slides and show a standby "reconnecting" screen with zero Cocktail data; resume normal rotation on the next successful check-in |
| Unattended runtime stability | Continuous operation for `>= 8 hours` without unbounded browser memory growth or frozen slide timers |
| Empty/sparse state handling | Graceful fallback display when 0 Cocktails are eligible (e.g., no Makeable Cocktails with a Hero Photo, or every eligible Cocktail excluded; pins never make an ineligible Cocktail eligible) or a Cocktail has 0 High-Rater Comments |

## Enforcement & Verification
- Automated client/integration tests covering empty states, simulated network drop + recovery, expired-token QR replacement, the 12-hour offline cutoff, immediate slide clearing upon Promotion Display Session revocation, and rotation updates after inventory, override, or Review changes (future `VER-XXX`).
- Preload next slide's Hero Photo prior to transition to prevent flicker or blank frames.

## Exceptions
- If a display starts cold with no network connectivity and no cached data, a clean offline/retrying state may be shown until initial data loads.
