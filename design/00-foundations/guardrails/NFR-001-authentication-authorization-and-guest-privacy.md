---
id: NFR-001
type: nfr
title: "Authentication, Authorization, and Guest Privacy"
altitude: foundation
status: active
owner: "@zalmb8"
updated: 2026-12-12
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-001: Authentication, Authorization, and Guest Privacy

## Rule Statement
Home Bar is a private, non-indexed (`noindex`) household application. All Catalog Viewer pages, Cocktail detail views, API read endpoints, and Cocktail Photo assets (including thumbnails and display variants) are gated and require an active **Guest Pass** (24-hour `HttpOnly` cookie), an authenticated **Household Co-Host** session, or—strictly for Promotion Mode reads (Promotion Deck, gated Hero Photos, and fresh Rolling QR Tokens)—a paired **Promotion Display Session**. Bar Guests unlock a Guest Pass without creating an account by presenting a valid **Rolling QR Token** (30–60 minute TTL), a Co-Host-generated **Invite Link** (default 24-hour TTL), or the active **House Code**; rotating the House Code immediately bumps the server-side access epoch and invalidates all active Guest Passes, Invite Links, and Rolling QR Tokens while keeping authenticated Co-Host sessions and paired Promotion Display Sessions intact. A non-allowlisted Google user without an active Guest Pass remains locked behind the Guest Access gate; if a Google-signed-in Bar Guest's Guest Pass expires or is revoked by a House Code rotation, their underlying Google identity session may remain intact, but all catalog reads, photo access, and Review writes are blocked until they unlock a fresh Guest Pass. Promotion Mode TVs and tablets are authorized without signing into Google on the display by pairing via a short-lived, single-use pairing code/QR approved by an authenticated Household Co-Host; the resulting **Promotion Display Session** is strictly read-only (zero admin write, Guest Access management, or Review privileges) and is the only credential that may render Promotion Mode or mint Rolling QR Tokens (Guest Passes and Co-Host sessions may not). Because the tokens it mints unlock Guest Passes and survive House Code rotation, it must be treated as a trusted household device credential: each Rolling QR Token is bound to both the access epoch and its minting Promotion Display Session, and the session persists until a Household Co-Host revokes it (individually or all-at-once, immediately invalidating every token it minted) or it goes 30 days without a successful check-in. Revoking a display does not end Guest Passes already redeemed from its tokens; full lockdown requires rotating the House Code and revoking all displays. Every write operation must also be authenticated via Google Identity (`EXT-001`): authenticated Bar Guests (`ACT-002`) holding a valid Guest Pass may only create, update, or delete their own Reviews (and neither updating a Co-Host-hidden Review nor deleting it and submitting a new one may clear its hidden moderation state, which is tied to the author and Cocktail), and only allowlisted Household Co-Hosts (`ACT-001`) may mutate Cocktails, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Guest Access settings (House Code / Invite Links), Promotion Mode Settings, paired Promotion Display Sessions, or moderate other users' Reviews. Application responses must never expose guest email addresses or internal identity tokens—only Google display name and profile avatar within gated views. Reviewer avatars are Home Bar-held copies (saved or refreshed at each sign-in) served behind Guest Access, so client devices and Promotion Mode displays never load profile images from Google directly. The Co-Host allowlist is a list of Google-verified email addresses kept in deployment configuration (not editable in the app) and is checked server-side on every Co-Host request, so removing an account takes effect as soon as the updated configuration is live. Co-Host sessions have a bounded maximum lifetime (never unlimited; the value is set by an `ADR` during `02-logical/`), and a deployment-level "sign out all Co-Hosts" action must exist for a lost or stolen device.

## Scope
- Guest Access gate (House Code verification, Rolling QR Token redemption, Invite Link redemption, Guest Pass session cookies, and search-engine `noindex` controls).
- All gated read endpoints, views, and media routes (Catalog Viewer, Cocktail details, Cocktail Photos, and Promotion Mode).
- All guest write paths (Review creation, update, deletion).
- All Household Co-Host administrative paths (Cocktail CRUD, image upload, Canonical Ingredient and Stocked Bottle management, inventory toggles, House Code rotation, Invite Link generation, Review moderation, Promotion Mode overrides, and Promotion Display Session pairing/revocation).
- Promotion Mode device pairing and Promotion Display Session read-only authorization boundaries.
- Persisted user profile records and session/token handling.
- Co-Host allowlist matching (deployment configuration), Co-Host session lifetime, and emergency Co-Host sign-out.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Unauthenticated access—or non-allowlisted Google user without an active Guest Pass—to catalog pages, read APIs, or Cocktail Photos | 100% blocked (redirect to House Code gate for HTML; `401 Unauthorized` for API/media routes) |
| Search-engine indexing protection | `robots.txt` disallow-all + `X-Robots-Tag: noindex, nofollow` on all routes |
| Guest Pass session TTL | `24 hours` maximum (`HttpOnly`, `Secure`, `SameSite=Lax` signed cookie), automatically expiring without manual action |
| Promotion Mode Rolling QR Token TTL | `30–60 minutes` (refreshed automatically on Promotion Mode background poll) |
| Co-Host Invite Link TTL | `24 hours` default, `7 days` maximum (no permanent unexpiring guest URLs); individual Invite Links cannot be revoked—only a House Code rotation revokes them |
| Revocation latency on House Code rotation | Immediate (`0` previously issued Guest Passes, Invite Links, or Rolling QR Tokens accepted after epoch increment) |
| Promotion Display pairing code/QR TTL & use | Short-lived (`<= 10 minutes`), single-use, Co-Host-approved, and rate-limited against brute-force guessing |
| Promotion Display Session scope & lifetime | Strictly read-only (Promotion Deck, gated Hero Photos, fresh Rolling QR Tokens); persistent until revoked or `30 days` without a successful check-in, whichever comes first; `100%` rejected (`403 Forbidden`) on any admin, Review write, or non-Promotion endpoint |
| Promotion Mode rendering or Rolling QR Token minting via a Guest Pass or Co-Host session | `100%` rejected (only a paired Promotion Display Session may render Promotion Mode or mint tokens; Co-Host Promotion Deck previews render without a live token) |
| Revocation latency on Promotion Display Session revocation | Immediate (`0` requests accepted from a revoked display—individual or revoke-all—and `0` Rolling QR Tokens minted by it redeemed after revocation) |
| Manual House Code entry brute-force protection | Rate-limited per client IP (e.g., `<= 10` failed attempts per 15 minutes) |
| Review write without both valid Guest Pass (or Co-Host session) and Google auth | 100% rejected (`401 Unauthorized`) |
| Non-allowlisted authenticated user attempting Co-Host action | 100% rejected (`403 Forbidden`) |
| Co-Host allowlist matching | Google-verified email only (unverified emails never match); re-checked on every Co-Host request, so `0` Co-Host requests from a removed account are accepted once the updated configuration is live |
| Co-Host session lifetime | Bounded maximum, never unlimited (value set by an `ADR` during `02-logical/`) |
| Emergency Co-Host sign-out (lost or stolen device) | A deployment-level action invalidates `100%` of Co-Host sessions; Co-Hosts sign in with Google again |
| Cross-user Review edit/delete attempt by non-Co-Host | 100% rejected (`403 Forbidden`) |
| Guest edit, or self-delete and resubmission, of a Co-Host-hidden Review | Must preserve `hidden` moderation state for that author and Cocktail (`0` self-unhide bypasses; only a Co-Host un-hide or hard-delete clears it) |
| Guest email / OAuth token leakage in API payloads or HTML | 0 occurrences |
| Reviews per Google user per Cocktail | At most 1 active Review (subsequent submissions update in place) |

## Enforcement & Verification
- Server-side authorization and Guest Pass epoch checks on every read, media, and mutation endpoint (never relying solely on client UI hiding or obscure media URLs).
- Auto-unlock redemption routes must strip entry tokens/codes from the browser URL via immediate HTTP redirect after setting the `HttpOnly` Guest Pass cookie.
- Automated integration/API tests verifying gate enforcement on pages/APIs/photos, TTL expiry, immediate House Code rotation revocation, Promotion Display Session pairing/scope isolation/immediate revocation (including minted-token invalidation)/30-day idle expiry, Promotion Mode rejection for Guest Pass and Co-Host sessions, `401`/`403` write checks, hidden-state persistence across guest edit and self-delete/resubmit, allowlist checks (verified-email matching, per-request re-check after allowlist removal, session lifetime, sign-out-all), and PII redaction (future `VER-XXX`).
- HTTPS/TLS enforced on all traffic and secure cookie/session flags (`HttpOnly`, `Secure`, `SameSite`).

## Exceptions
- The minimal House Code entry screen, Co-Host Google Sign-In initiation, token-redemption endpoint, and unpaired Promotion Mode pairing screen (displaying only a pairing code/QR) are necessarily reachable prior to obtaining a Guest Pass or Promotion Display Session, but must render zero Cocktail data, Cocktail Photos, or guest Reviews.
- None for admin authorization, photo gating, or PII redaction. Temporary local development bypasses must never be enabled in deployed environments.
