---
id: NFR-001
type: nfr
title: "Authentication, Authorization, and Guest Privacy"
altitude: foundation
status: draft
owner: "@zalmb8"
updated: 2026-12-09
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-001: Authentication, Authorization, and Guest Privacy

## Rule Statement
Home Bar is a private, non-indexed (`noindex`) household application. All Catalog Viewer pages, Cocktail detail views, API read endpoints, and Cocktail Photo assets (including thumbnails and display variants) are gated and require either an active **Guest Pass** (24-hour `HttpOnly` cookie) or an authenticated **Household Co-Host** session. Bar Guests unlock a Guest Pass without creating an account by presenting a valid **Rolling QR Token** (30–60 minute TTL), a Co-Host-generated **Invite Link** (default 24-hour TTL), or the active **House Code**; rotating the House Code immediately bumps the server-side access epoch and invalidates all active Guest Passes, Invite Links, and Rolling QR Tokens while keeping authenticated Co-Host sessions intact. Every write operation must also be authenticated via Google Identity (`EXT-001`): authenticated Bar Guests (`ACT-002`) holding a valid Guest Pass may only create, update, or delete their own Reviews, and only allowlisted Household Co-Hosts (`ACT-001`) may mutate Cocktails, Canonical Ingredients, On-Hand Inventory, Guest Access settings (House Code / Invite Links), Promotion Mode configuration, or moderate other users' Reviews. Application responses must never expose guest email addresses or internal identity tokens—only Google display name and profile avatar URL within gated views.

## Scope
- Guest Access gate (House Code verification, Rolling QR Token redemption, Invite Link redemption, Guest Pass session cookies, and search-engine `noindex` controls).
- All gated read endpoints, views, and media routes (Catalog Viewer, Cocktail details, Cocktail Photos, and Promotion Mode).
- All guest write paths (Review creation, update, deletion).
- All Household Co-Host administrative paths (Cocktail CRUD, image upload, inventory toggles, House Code rotation, Invite Link generation, Review moderation, Promotion Mode overrides).
- Persisted user profile records and session/token handling.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Unauthenticated access to catalog pages, read APIs, or Cocktail Photos | 100% blocked (redirect to House Code gate for HTML; `401 Unauthorized` for API/media routes) |
| Search-engine indexing protection | `robots.txt` disallow-all + `X-Robots-Tag: noindex, nofollow` on all routes |
| Guest Pass session TTL | `24 hours` maximum (`HttpOnly`, `Secure`, `SameSite=Lax` signed cookie), automatically expiring without manual action |
| Promotion Mode Rolling QR Token TTL | `30–60 minutes` (refreshed automatically on Promotion Mode background poll) |
| Co-Host Invite Link TTL | `24 hours` default (bounded expiration; no permanent unexpiring guest URLs) |
| Revocation latency on House Code rotation | Immediate (`0` previously issued Guest Passes, Invite Links, or Rolling QR Tokens accepted after epoch increment) |
| Manual House Code entry brute-force protection | Rate-limited per client IP (e.g., `<= 10` failed attempts per 15 minutes) |
| Review write without both valid Guest Pass (or Co-Host session) and Google auth | 100% rejected (`401 Unauthorized`) |
| Non-allowlisted authenticated user attempting Co-Host action | 100% rejected (`403 Forbidden`) |
| Cross-user Review edit/delete attempt by non-Co-Host | 100% rejected (`403 Forbidden`) |
| Guest email / OAuth token leakage in API payloads or HTML | 0 occurrences |
| Reviews per Google user per Cocktail | At most 1 active Review (subsequent submissions update in place) |

## Enforcement & Verification
- Server-side authorization and Guest Pass epoch checks on every read, media, and mutation endpoint (never relying solely on client UI hiding or obscure media URLs).
- Auto-unlock routes (`/enter` or equivalent) must strip entry tokens/codes from the browser URL via immediate HTTP redirect after setting the `HttpOnly` Guest Pass cookie.
- Automated integration/API tests verifying gate enforcement on pages/APIs/photos, TTL expiry, immediate House Code rotation revocation, `401`/`403` write checks, allowlist checks, and PII redaction (future `VER-XXX`).
- HTTPS/TLS enforced on all traffic and secure cookie/session flags (`HttpOnly`, `Secure`, `SameSite`).

## Exceptions
- The minimal House Code entry screen, Co-Host Google Sign-In initiation, and token-redemption endpoint are necessarily reachable prior to obtaining a Guest Pass, but must render zero Cocktail data, Cocktail Photos, or guest Reviews.
- None for admin authorization, photo gating, or PII redaction. Temporary local development bypasses must never be enabled in deployed environments.
