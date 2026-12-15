---
id: EXT-001
type: ext
title: "Google Identity Provider"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  governed_by: [NFR-001]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: EXT-000
---

# EXT-001: Google Identity Provider

## Overview
Google OAuth 2.0 / OpenID Connect identity service used by Home Bar to authenticate both unlocked **Bar Guests** (`ACT-002`) leaving Reviews and allowlisted **Household Co-Hosts** (`ACT-001`) managing the bar (including bypassing the Guest Access gate). Using Google Identity avoids managing per-user passwords, pairs with the Guest Pass gate to prevent anonymous spam, and provides verified display names and profile avatars for Reviews and Promotion Mode slides.

## Integration Surface
- **Documentation / Portal:** Google Cloud Console (OAuth Consent Screen & Web Application Client credentials) / Google OpenID Connect Discovery.
- **Auth Mechanism:** Standard OAuth 2.0 Authorization Code flow with OpenID Connect (`openid`, `profile`, `email` scopes).
- **Environment Parity:** Separate OAuth redirect URIs (or separate client IDs) configured for local development vs. deployed production URL.

## Operational Constraints
- **OAuth Consent Screen Mode:** Publish the Google OAuth consent screen to **Production** (requesting only the non-sensitive `openid`, `profile`, and `email` scopes, which require no Google app verification) so invited guests do not hit Testing mode's 100-user cap or 7-day token expiration.
- **Rate Limits / Quotas:** Standard Google OAuth login quotas far exceed personal household traffic (`< 50` concurrent guests).
- **SLA / Availability:** High-availability public identity service; external dependency for initiating new sign-in sessions.
- **Data Residency / PII Notes:** Home Bar requests only basic identity claims (`sub`, `name`, `picture`, `email`). The `picture` image is copied into Home Bar at each sign-in and served from there, so Google's image servers are contacted only during sign-in. The `email` claim is used solely on the server for Co-Host allowlist matching (and only when Google marks it verified) and is never exposed in Catalog, Review, Promotion Mode, or programmatic API responses (`NFR-001`).

## Failure & Degradation Strategy
- **Non-OAuth paths remain unaffected:** Guest-gated Catalog Viewer browsing (for visitors with a valid Guest Pass), paired Promotion Mode displays holding an active **Promotion Display Session**, and programmatic **API Client** reads and writes (`FLW-005`, authenticated via **API Token**) continue operating normally even if Google OAuth endpoints are temporarily unreachable (reviewer avatars are served from Home Bar's own copies).
- **Sign-in degradation:** If Google sign-in fails or times out, surface a clear non-destructive message prompting the guest to retry without losing read access; existing valid application sessions remain active until expiration.
- **Avatar fallback:** If Home Bar could not copy a reviewer's Google profile image at sign-in (or the user has none), render a clean initials fallback badge rather than a broken image icon.
