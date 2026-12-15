---
id: FLW-004
type: flw
title: "Manage Guest Access, Moderation, and Promotion Displays"
altitude: context
status: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  parent: [SYS-001]
  involves: [ACT-001]
  consumes: [EXT-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004]
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # blocked_by: [QST-001]
  # supersedes: FLW-000
---

# FLW-004: Manage Guest Access, Moderation, and Promotion Displays

## Trigger & Outcome
- **Trigger:** An authenticated Household Co-Host (`ACT-001`) manages private bar operations from their phone or laptop: generating an expiring Invite Link, rotating the House Code, moderating guest Reviews (hiding, un-hiding, or removing unwanted content), configuring **Promotion Mode Settings** (pin/exclude overrides and rotation defaults), pairing and revoking **Promotion Display Sessions** for household TVs and tablets, or creating and revoking **API Tokens** for household **API Clients** (`ACT-003`).
- **Happy-Path Outcome:**
  - **Guest Access:** Generated Invite Links expire cleanly after their TTL (24 hours by default, at most 7 days; individual links cannot be revoked, so cancelling one means rotating the House Code), and rotating the House Code immediately increments the access epoch—revoking all active Guest Passes, Invite Links, and Rolling QR Tokens while keeping Co-Host sessions, paired Promotion Mode displays, and active **API Tokens** uninterrupted (TVs pick up fresh Rolling QR Tokens within 60 seconds per `NFR-003`).
  - **Review Moderation:** Co-Hosts can either **soft-hide/un-hide** a Review (suppressing it from Catalog Viewer pages, aggregate ratings, and Promotion Mode while keeping it hidden until explicitly un-hidden, even if the author edits it or deletes it and submits again, per `NFR-001`) or **hard-delete** it (permanently removing the record and clearing any hide, allowing a fresh, visible Review later); changes propagate to paired displays within 60 seconds.
  - **Promotion Mode Settings:** Pin/exclude overrides and rotation defaults are persisted (included in portable exports per `NFR-004`) and reflected on paired displays within 60 seconds; pinned Cocktails are shown first in each rotation cycle only while **Makeable** with a **Hero Photo** (dropping off automatically if a required ingredient goes `Out of Stock` or all photos are removed, and resuming once eligible again).
  - **Display Pairing & Revocation:** Approving a short-lived pairing code/QR grants the target TV or tablet a persistent, strictly read-only **Promotion Display Session** (with an optional device label, listed with its last check-in time); revoking an individual display or revoking all displays immediately terminates its access and invalidates every Rolling QR Token it minted, and the display clears cached slides on its next check (`NFR-001`, `NFR-003`). Displays with no successful check-in for 30 days expire automatically.
  - **API Token Management:** Creating a token records its label, **API Token Scope** (`read`, `write`, or `admin`), and bounded expiry (never unlimited; cap set in `02-logical/`), revealing the raw token secret once at creation so the Co-Host can configure an **API Client** (`FLW-005`). Co-Hosts view active tokens (label, scope, expiry, and last-used time) and may revoke them individually or all-at-once with immediate effect (`NFR-001`). Because paired displays and API Tokens survive House Code rotation, full lockdown (for example, after a leaked QR code, a lost tablet, or a compromised script) means rotating the House Code, revoking all displays, and revoking all API Tokens.

## Sequence Diagram
```mermaid
sequenceDiagram
    participant Host as ACT-001: Household Co-Host
    participant Sys as SYS-001: Home Bar
    participant Google as EXT-001: Google Identity Provider
    opt Not yet signed in as Co-Host
        Host->>Sys: Open bar operations controls & initiate sign-in
        Sys->>Google: OAuth / OIDC authentication request
        Google-->>Sys: Verified identity claims (sub, email, name, picture)
        Sys->>Sys: Verify Google-verified email against Co-Host allowlist (deployment config)
        Sys-->>Host: Grant Co-Host session (bypasses Guest Access gate)
    end
    alt Manage Guest Access
        Host->>Sys: Generate 24h Invite Link or rotate House Code
        Sys->>Sys: Mint expiring Invite Link or increment access epoch (revoking prior Guest Passes & tokens)
        Sys-->>Host: Return Invite Link or confirm new active House Code
    else Moderate Guest Review
        Host->>Sys: Hide, un-hide, or delete a guest Review
        Sys->>Sys: Update moderation state & recompute Cocktail aggregate rating / High-Rater Comments
        Sys-->>Host: Confirm moderation update (propagates to Promotion Mode <= 60s)
    else Configure Promotion Mode Overrides
        Host->>Sys: Pin/exclude Cocktails or update rotation defaults
        Sys->>Sys: Persist Promotion Mode Settings (applied only to Makeable Cocktails with a Hero Photo at display time)
        Sys-->>Host: Confirm updated Promotion Deck preview (no live Rolling QR Token)
    else Pair or Revoke Promotion Displays
        Host->>Sys: Enter/scan TV pairing code (+ optional device label) OR revoke display(s)
        Sys->>Sys: Validate single-use pairing code & issue read-only Promotion Display Session, OR revoke target session(s) & invalidate their minted Rolling QR Tokens
        Sys-->>Host: Confirm paired displays list (labels & last check-in)
    else Manage API Tokens
        Host->>Sys: Create labeled, scoped API Token (read/write/admin + bounded expiry) OR revoke token(s)
        Sys->>Sys: Persist token metadata & non-reversible verification material (return secret once), OR immediately revoke target token(s)
        Sys-->>Host: Return one-time token secret or confirm active API Tokens list (label, scope, expiry, last-used)
    end
```

## Data Movement & Trust Boundaries
- All operations in this flow require server-side verification that the caller holds a Co-Host session authenticated via `EXT-001` whose verified email is on the current allowlist, re-checked on every request (`NFR-001`); Promotion Display Sessions and Bar Guests are strictly barred from every endpoint in this flow, and **API Tokens** (`ACT-003`) are strictly barred from the **Manage API Tokens** branch (while `write`/`admin` tokens may invoke specific operational actions in `FLW-005`).
- Rotating the House Code atomically updates the active code and increments the Guest Access epoch while leaving Co-Host sessions, paired Promotion Display Sessions, and active API Tokens untouched (`NFR-001`, `NFR-003`).
- Device pairing exchanges a short-lived (`<= 10m`), single-use pairing code/QR for a persistent, strictly read-only **Promotion Display Session** so the unattended TV/tablet never receives Co-Host credentials or interacts with `EXT-001` (`NFR-001`). Rolling QR Tokens are bound to both the access epoch and the minting Promotion Display Session, so revoking a display rejects its outstanding tokens immediately; Guest Passes already redeemed from them last until expiry or House Code rotation.
- Creating an **API Token** reveals the raw secret once at issuance and stores only non-reversible verification material alongside label, scope, expiry, and last-used metadata; revoking a token in-app or invoking the deployment-level revoke-all kill switch invalidates it immediately (`NFR-001`). Revoking a single `write` or `admin` API Token does not revoke Invite Links it already minted (revocable via House Code rotation) or Promotion Display Sessions it already paired (revocable via display revocation), so full lockdown requires all three steps.
- Promotion Mode Settings (pin/exclude overrides and rotation defaults) are persisted for portable backup (`NFR-004`), while ephemeral secrets (House Code secrets, OAuth tokens, active Promotion Display Session credentials, and API Token credentials) are excluded from portable exports.

## Failure Paths
| Step / Failure | Recovery or Compensation |
| :--- | :--- |
| Non-allowlisted Google account attempts any Guest Access, API Token management, moderation, override, or display-pairing action | Reject the administrative action cleanly (`NFR-001`); leave users with a valid Guest Pass in standard Bar Guest permissions, and keep users without a Guest Pass (e.g., signed in from the locked gate screen) behind the Guest Access gate until they redeem a Rolling QR Token, Invite Link, or House Code. |
| A Co-Host is removed from the allowlist in deployment configuration | Once the updated configuration is live, reject every Co-Host request from that account (it keeps Bar Guest access only with a valid Guest Pass); Promotion Display Sessions it paired and API Tokens it created stay active until a remaining Co-Host revokes them or they expire (`NFR-001`). |
| A Co-Host's phone or laptop is lost or stolen | Use the deployment-level sign-out-all action to end every Co-Host session; Co-Hosts sign in with Google again. If the device could also reach a paired display, Guest Pass, or stored API Token, follow full lockdown (rotate the House Code, revoke all displays, and revoke all API Tokens in-app or via the deployment-level kill switch). |
| An API Token (including `admin` scope) attempts to create, list, or revoke API Tokens | Reject cleanly (`NFR-001`); API Token management is restricted exclusively to Google-authenticated Co-Host browser sessions. |
| Co-Host submits an expired, already-used, or mistyped display pairing code | Reject pairing with a clear prompt to read the fresh code shown on the TV/tablet; rate-limit repeated invalid attempts (`NFR-001`). |
| Co-Host pins a Cocktail that is currently un-Makeable or has 0 photos | Save the pin intent while noting that the Cocktail will only appear on Promotion Mode once all required ingredients are `In Stock` and it has a designated Hero Photo. |
| Co-Host revokes a display that is already offline or previously revoked | Complete idempotently server-side; the next time that display reconnects, its revoked session is rejected immediately and it clears cached slides to show the unpaired pairing screen; if it stays offline, it stops showing cached Cocktail data after 12 hours (`NFR-001`, `NFR-003`). |
| A guest asks for their Reviews to be removed | A Co-Host hard-deletes that guest's Reviews; what then happens to the guest's stored User Profile is defined at the logical altitude. |
| Transient storage or database error during an operational update | Return an actionable error state without leaving partial epoch increments, orphaned display sessions, or inconsistent moderation states. |
