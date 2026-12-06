---
id: NFR-001
type: nfr
title: "Authentication, Authorization, and Guest Privacy"
altitude: foundation
status: draft
owner: "@zalmb8"
updated: 2026-12-05
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-001: Authentication, Authorization, and Guest Privacy

## Rule Statement
Public catalog browsing and Promotion Mode are read-only and require no authentication. Every write operation must be authenticated via Google Identity (`EXT-001`): authenticated Bar Guests (`ACT-002`) may only create, update, or delete their own Reviews, and only allowlisted Household Co-Hosts (`ACT-001`) may mutate Cocktails, Canonical Ingredients, On-Hand Inventory, Promotion Mode configuration, or moderate other users' Reviews. Public responses must never expose guest email addresses or internal identity tokens—only Google display name and profile avatar URL.

## Scope
- All public read endpoints and views (Catalog Viewer, Cocktail details, Promotion Mode).
- All guest write paths (Review creation, update, deletion).
- All Household Co-Host administrative paths (Cocktail CRUD, image upload, inventory toggles, Review moderation, Promotion Mode overrides).
- Persisted user profile records and session/token handling.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Unauthenticated write attempts (Reviews or admin actions) | 100% rejected (`401 Unauthorized`) |
| Non-allowlisted authenticated user attempting Co-Host action | 100% rejected (`403 Forbidden`) |
| Cross-user Review edit/delete attempt by non-Co-Host | 100% rejected (`403 Forbidden`) |
| Guest email / OAuth token leakage in public API payloads or HTML | 0 occurrences |
| Reviews per Google user per Cocktail | At most 1 active Review (subsequent submissions update in place) |

## Enforcement & Verification
- Server-side authorization checks on every mutation endpoint (never relying solely on client UI hiding).
- Automated integration/API tests verifying `401`/`403` enforcement, allowlist checks, and public payload redaction (future `VER-XXX`).
- HTTPS/TLS enforced on all public traffic and secure cookie/session flags (`HttpOnly`, `Secure`, `SameSite`).

## Exceptions
- None for admin authorization or PII redaction. Temporary local development bypasses must never be enabled in deployed environments.
