---
id: DOM-001
type: dom
title: "User Profile and Identity"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [CMP-001]
  governed_by: [NFR-001, NFR-004, ADR-002, ADR-003]
---

# DOM-001: User Profile and Identity

## Overview
Models the Google-authenticated identity aggregate owned exclusively by `CMP-001` (*Access, Identity, and Pairing*):

1. **`UserProfile` (`user_profiles`):** The persisted identity record for a Google-authenticated **Household Co-Host** (`ACT-001`) or **Bar Guest** (`ACT-002`), storing stable Google subject ID, display name, server-only verified email (solely for per-request `COHOST_ALLOWLIST` evaluation), and the content-hash pointer to their Home Bar-held WebP avatar copy (`ADR-003`).
2. **`UserSession` (`user_sessions`):** The server-side session record backing the `HttpOnly` `hb_identity` cookie, enforcing bounded lifetime (`14 days` hard cap, `7 days` sliding idle timeout) and deployment-level emergency Co-Host sign-out (`COHOST_SESSION_GENERATION`, `ADR-002`).
3. **`OidcAuthTransaction` (`hb_oidc_tx` — transient signed cookie, non-persisted):** The short-lived (`10-minute`) HMAC-SHA256 transaction envelope binding OAuth `state`, `nonce`, PKCE `codeVerifier`, and same-origin `returnTo` during `CTR-001` sign-in.

This model explicitly resolves **`REV-002 [D6]`** (exact `UserProfile` deletion and export-exclusion lifecycle after a Co-Host removes a guest's Reviews on request).

## Logical Attributes

### 1. `UserProfile` (`user_profiles`)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | UUIDv7 | Yes | Immutable opaque primary identifier; never a sequential integer (`ADR-004`). |
| `googleSub` | String (`<= 255`) | Yes | Unique, immutable Google OIDC `sub` claim (`CTR-001`). Never exposed in public/guest payloads. |
| `displayName` | String (`1..120`) | Yes | Trimmed Google `name` claim refreshed on every sign-in (fallback `"Bar Guest"` if absent—never populated from `email`). Exposed inside gated views and portable exports. |
| `verifiedEmail` | String (`<= 320`) | No | Nullable lowercase trimmed email populated **only** when Google OIDC returns `email_verified === true`; otherwise `null`. **Strictly server-only** for per-request `COHOST_ALLOWLIST` matching; `0` occurrences in HTML, JSON APIs, logs, or portable exports (`NFR-001`, `NFR-004`). |
| `avatarHash16` | String (`16` hex) | No | Nullable first 16 lowercase hex chars of SHA-256 of the processed `128×128` WebP avatar stored at `avatars/{userId}/{avatarHash16}.webp` (`ADR-003`). `null` renders an initials fallback badge. |
| `createdAt` | Timestamp (UTC) | Yes | Immutable ISO-8601 UTC creation timestamp. |
| `updatedAt` | Timestamp (UTC) | Yes | Updated whenever `displayName`, `verifiedEmail`, or `avatarHash16` changes on sign-in. |
| `isCoHost` *(derived)* | Boolean | Derived | **Never persisted.** Computed on every request as `verifiedEmail !== null && COHOST_ALLOWLIST.has(verifiedEmail)` (`NFR-001`, `ADR-002`). |

### 2. `UserSession` (`user_sessions`)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | UUIDv7 | Yes | Immutable opaque primary identifier. |
| `userProfileId` | UUIDv7 (FK) | Yes | References `user_profiles.id` (`ON DELETE CASCADE`). |
| `tokenHash` | Bytes (`32`) | Yes | Unique `SHA-256` digest of the `256-bit` CSPRNG `hb_identity` cookie value (`ADR-002`). Raw cookie token is never persisted. |
| `deploymentGen` | String (`1..64`) | Yes | Captured from `env.COHOST_SESSION_GENERATION` at creation; must equal current env value on every request (`ADR-002`). |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp. |
| `expiresAt` | Timestamp (UTC) | Yes | Fixed at `createdAt + 14 days` (`1,209,600s`); non-extendable hard cap (`NFR-001`, `ADR-002`). |
| `lastSeenAt` | Timestamp (UTC) | Yes | Initialized to `createdAt`; updated at most once every `15 minutes` (`900s`) via conditional `WHERE` guard. Sessions with `now - lastSeenAt > 7 days` (`604,800s`) are idle-expired (`ADR-002`, `ADR-004`). |
| `revokedAt` | Timestamp (UTC) | No | Nullable; `null` while active. Set on explicit logout, CLI `signout-all-cohosts`, or `UserProfile` purge. |
| `status` *(derived)* | Enum | Derived | `Active` (`revokedAt IS NULL AND now < expiresAt AND now - lastSeenAt <= 7d AND deploymentGen == env.COHOST_SESSION_GENERATION`), `Revoked`, `IdleExpired`, or `Expired`. |

### 3. `OidcAuthTransaction` (`hb_oidc_tx` — Stateless Cookie)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `v` | Integer | Yes | Fixed `1`; signed compact token `otx1.<base64url(json)>.<base64url(mac)>` using HKDF `oidc-tx` subkey. |
| `state` | String (`128+` bits) | Yes | CSPRNG CSRF binding matched in constant time on callback. |
| `nonce` | String (`128+` bits) | Yes | CSPRNG OIDC ID token replay binding. |
| `codeVerifier` | String (`256` bits) | Yes | PKCE `S256` verifier sent to Google token endpoint (`CTR-001`). |
| `returnTo` | String | Yes | Validated same-origin relative path (`/` prefix, never `//`). |
| `iat` / `exp` | Unix Seconds | Yes | Hard `10-minute` (`600s`) TTL (`exp = iat + 600`); cleared immediately upon callback. |

## Relationships & Cardinality
- `UserProfile` **1 : 0..N** `UserSession` — A user may hold concurrent Google identity sessions across devices (e.g., phone and laptop); deleting a `UserProfile` cascades and deletes all its `UserSession` rows.
- `UserProfile` **1 : 0..1** Home Bar-held avatar blob (`CMP-005` / `CTR-007`) — Active object key `avatars/{userId}/{avatarHash16}.webp` when `avatarHash16` is non-null; superseding or deleting `avatarHash16` atomically enqueues the old object key into `media_deletion_outbox` (`ADR-003`).
- `UserProfile` **1 : 0..N** `Review` (`DOM-005`, owned by `CMP-003`) — Referenced by `Review.authorUserId`; `UserProfile` cannot be purged while any `Review` or retained per-(author, Cocktail) moderation hide exists (`REV-002 [D6]`).
- `UserProfile` **0..1 : 0..N** `ApiToken` (`DOM-002`) — Referenced by `ApiToken.createdByUserId` with **`ON DELETE SET NULL`**, paired with immutable `ApiToken.createdByDisplayName` snapshot so purging a former Co-Host's profile never breaks `API Token` audit trails (`ADR-002`, `REV-004 [D5]`).

## Business Invariants
1. **Zero Raw OAuth Token Persistence (`NFR-001`, `ADR-002`):** Google `access_token`, `refresh_token`, and raw `id_token` strings are never persisted in `UserProfile`, `UserSession`, or any other table.
2. **Verified-Email-Only Allowlist Matching (`NFR-001`, `ADR-002`):** `verifiedEmail` is populated strictly when `email_verified === true`; unverified emails store `null`. Co-Host status is never cached in `UserProfile`, `UserSession`, or cookies—it is evaluated per request against `COHOST_ALLOWLIST` so removing an account takes immediate effect (`0` Co-Host requests accepted after config reload).
3. **Zero Email Exposure (`NFR-001`, `NFR-004`):** `verifiedEmail` is never returned in any browser HTML, JSON API response, error message, or portable export. Portable exports (`CMP-005`) project only `{ id, displayName, avatarHash16 }` for non-purged profiles alongside their `media/avatars/...` files, and exclude `user_sessions` completely.
4. **Separation from Guest Pass (`NFR-001`, `FLW-002`):** A `UserSession` (`hb_identity`) does **not** grant **Guest Access** to non-allowlisted Bar Guests. If a Bar Guest's `hb_guest_pass` expires or is revoked by a House Code rotation, `UserSession` remains intact (so unlocking a fresh Guest Pass restores Review capability without repeating Google sign-in), while `100%` of catalog, photo, and Review requests remain blocked until a valid Guest Pass is held.
5. **Bounded Session Lifetime & Emergency Sign-Out (`NFR-001`, `ADR-002`):** No `UserSession` may remain valid past `createdAt + 14 days` or `lastSeenAt + 7 days`. Changing `COHOST_SESSION_GENERATION` in deployment configuration immediately invalidates `100%` of prior-generation `UserSession` rows on the first request (`0` stale Co-Host sessions accepted).
6. **Avatar Refresh & Deduplication (`ADR-003`):** On each Google sign-in, if `CMP-005` produces a new `avatarHash16` differing from the stored value, `UserProfile.avatarHash16` updates and the prior key `avatars/{userId}/{oldHash16}.webp` is enqueued in `media_deletion_outbox` in the same DB transaction. Avatar fetch/processing failures never block sign-in and retain any prior stored avatar copy.
7. **Guest `UserProfile` Purge Lifecycle (`REV-002 [D6]`):**
   - Hard-deleting one or more Reviews (`CTR-005`) does **not** automatically delete the author's `UserProfile` (preventing unexpected mid-session sign-out when moderating an individual Review).
   - When a Bar Guest requests full removal of their Reviews and profile (`FLW-004`), a Co-Host (or `admin` API Client) hard-deletes all of that guest's Reviews (`CTR-005`, which clears any retained hides per `conceptual-domain.md` Rule 4) and then invokes **User Profile purge** (`DELETE /api/v1/users/{userId}?confirm=true`, `CTR-002`).
   - **Purge Guard:** Purge is permitted **only** when (a) the profile is **not** currently on `COHOST_ALLOWLIST`, (b) the profile has **`0` remaining `Review` rows**, and (c) the profile has **`0` retained per-(author, Cocktail) moderation hide records** (`DOM-005`). Rejecting purge while retained hides exist prevents bypassing `NFR-001`'s soft-hide invariant.
   - **Atomic Purge Effects:** Within one PostgreSQL transaction, `CMP-001` deletes all `user_sessions` for `userId`, enqueues `avatars/{userId}/{avatarHash16}.webp` (if non-null) into `media_deletion_outbox` (`ADR-003`), and deletes the `user_profiles` row (triggering `ON DELETE SET NULL` on any historical `api_tokens.created_by_user_id` while preserving `created_by_display_name` and `"Former Co-Host"` badge semantics).
   - **Export Exclusion (`NFR-004`):** Because both the `user_profiles` row and its avatar object are deleted, the purged guest's `displayName` and avatar copy are **100% excluded from all future portable exports**. If that person later unlocks a Guest Pass and signs in with Google again, a brand-new `UserProfile` row is created with a fresh UUIDv7 `id`.

## State Machine

### `UserProfile` Lifecycle (`REV-002 [D6]`)
```mermaid
stateDiagram-v2
    [*] --> Active : firstGoogleSignIn()
    Active --> Active : subsequentGoogleSignIn() [refresh displayName, verifiedEmail, avatarHash16]
    Active --> Purged : purgeGuestProfile() [not allowlisted, 0 Reviews, 0 retained hides, confirm=true]
    Purged --> [*]
```

### `UserSession` (`hb_identity`) Lifecycle
```mermaid
stateDiagram-v2
    [*] --> Active : createSession() [valid OIDC callback]
    Active --> Active : touchLastSeen() [now - lastSeenAt >= 15m]
    Active --> Revoked : logout() / signOutAllCoHosts() / purgeGuestProfile()
    Active --> IdleExpired : idleTimeout() [now - lastSeenAt > 7d]
    Active --> Expired : maxLifetimeReached() [now >= createdAt + 14d]
    Revoked --> [*]
    IdleExpired --> [*]
    Expired --> [*]
```

## Transition Rules
| Entity | From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- | :--- |
| `UserProfile` | `[*]` | `Active` | `firstGoogleSignIn()` | Valid `CTR-001` ID token (`iss`, `aud`, `exp`, `nonce`, signature verified); `googleSub` not present in `user_profiles`. Sets `verifiedEmail` only if `email_verified === true`; best-effort avatar copy via `CMP-005`. |
| `UserProfile` | `Active` | `Active` | `subsequentGoogleSignIn()` | Valid `CTR-001` ID token matching existing `googleSub`. Updates `displayName`, `verifiedEmail` (`null` if unverified), and `avatarHash16` (if changed, atomically enqueues prior avatar key in `media_deletion_outbox`). |
| `UserProfile` | `Active` | `Purged` | `purgeGuestProfile()` | Caller is `COHOST_BROWSER` or `API_TOKEN (admin)`; `confirm=true` supplied (`409 CONFIRMATION_REQUIRED` otherwise); target `isCoHost === false`; `0` remaining `Review` rows and `0` retained moderation hide rows (`409 REFERENCE_CONFLICT` otherwise). Atomically deletes `UserSession`s, enqueues avatar blob deletion in `media_deletion_outbox`, deletes `user_profiles` row (`api_tokens.created_by_user_id` set to `NULL`). |
| `UserSession` | `[*]` | `Active` | `createSession()` | Immediately follows `UserProfile` upsert in OIDC callback. Generates `256-bit` CSPRNG token, stores `SHA-256` hash, captures `deploymentGen = env.COHOST_SESSION_GENERATION`, sets `expiresAt = createdAt + 14d`, `lastSeenAt = createdAt`. |
| `UserSession` | `Active` | `Active` | `touchLastSeen()` | Valid active session AND `now - lastSeenAt >= 15 minutes`; non-blocking conditional `UPDATE` sets `lastSeenAt = now`. |
| `UserSession` | `Active` | `Revoked` | `logout()` / `signOutAllCoHosts()` / `purgeGuestProfile()` | Explicit user logout (`POST /api/v1/auth/logout`), `COHOST_SESSION_GENERATION` mismatch on request (`deploymentGen != env.COHOST_SESSION_GENERATION`), CLI `homebar auth signout-all-cohosts`, or parent `UserProfile` purge. `0` subsequent requests accepted. |
| `UserSession` | `Active` | `IdleExpired` | `idleTimeout()` | `revokedAt IS NULL` AND `now - lastSeenAt > 7 days` (`604,800s`). Request rejected (`401 COHOST_SESSION_EXPIRED` for Co-Host routes or cleared `hb_identity` cookie). |
| `UserSession` | `Active` | `Expired` | `maxLifetimeReached()` | `revokedAt IS NULL` AND `now >= expiresAt` (`createdAt + 14 days`). Non-extendable; server clears `hb_identity` cookie and rejects protected requests (`401`). |
