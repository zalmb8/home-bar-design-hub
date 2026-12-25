---
id: DOM-002
type: dom
title: "Guest Access Policy, Display Sessions, and API Tokens"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-24
links:
  parent: [CMP-001]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
  informed_by: [RFC-001, RFC-002]
---

# DOM-002: Guest Access Policy, Display Sessions, and API Tokens

## Overview
Models the private access-control, device-pairing, and programmatic credential aggregates owned exclusively by `CMP-001` (*Access, Identity, and Pairing*):

1. **`GuestAccessPolicy` (`guest_access_policy`):** Singleton household **House Code** and **Access Epoch** configuration governing manual gate entry and stateless HMAC-SHA256 signed tokens (**`GuestPassToken`**, **`InviteLinkToken`**, **`RollingQrToken`**).
2. **`DisplayPairingCode` (`display_pairing_codes`):** Short-lived (`<= 10 minutes`), single-use pairing challenges exchanged by unattended TVs/tablets and **Household Co-Hosts** (or `admin` **API Clients**) to bootstrap read-only displays without Google sign-in.
3. **`PromotionDisplaySession` (`promotion_display_sessions`):** Persistent, strictly read-only paired display credentials with `30-day` idle expiry, `15-minute` throttled `lastCheckInAt` updates, and immediate revocation that invalidates all minted **Rolling QR Tokens**.
4. **`ApiToken` (`api_tokens`):** Labeled, scoped (`read` / `write` / `admin`), bounded-lifetime (`[1h, 365d]`, `90d` default, no idle expiry) programmatic credentials for household **API Clients** (`ACT-003`), supporting `5-minute` throttled `lastUsedAt`, deployment-level kill switch (`API_TOKEN_GENERATION`), and creator audit attribution with `"Former Co-Host"` visibility.
5. **Supporting Security Records (`RateLimitBucket`, `IdempotencyRecord`):** Relational persistence for restart-safe auth/pairing brute-force limits and `24-hour` `Idempotency-Key` replay protection (`ADR-004`).

**Export Exclusion (`NFR-004`, `ADR-001`, `ADR-002`):** **100%** of tables and secrets modeled in `DOM-002` are strictly excluded from all portable backups and exports.

## Logical Attributes

### 1. `GuestAccessPolicy` (`guest_access_policy` — Singleton Row)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | Integer | Yes | Fixed `1` (`CHECK (id = 1)`); enforces single-household singleton row. Bootstrapped idempotently at startup / post-restore (`INSERT ... ON CONFLICT (id) DO NOTHING`) because `guest_access_policy` is excluded from portable backups (`ADR-001` §6). |
| `accessEpoch` | BigInt | Yes | Starts at `1` on bootstrap; monotonically incremented (`accessEpoch + 1`) atomically on every House Code rotation (`NFR-001`). Read directly from DB (no stale in-memory TTL cache). |
| `houseCodeHash` | String | Yes | Salted Argon2id (`m=19456 KiB, t=2, p=1`, or `scrypt` fallback per `ADR-002`) over canonicalized House Code (trim, Unicode NFC, uppercased UTF-8). Custom codes are `12..64` chars when set (`RFC-002`); codes set earlier may be shorter and stay valid until rotated. Initialized at bootstrap with a CSPRNG unambiguous 8-char code (`XXXX-XXXX`, 32-char alphabet excluding `0, O, 1, I, L`). Used exclusively on public `POST /api/v1/auth/house-code` verification in constant time. |
| `houseCodeCiphertext` | Bytes | Yes | AES-256-GCM ciphertext of canonical House Code encrypted with HKDF-SHA256 `house-code-aead` subkey, enabling Co-Host and `admin` API Client reads (`GET /api/v1/access/house-code`) without storing plaintext (`ADR-002`). |
| `houseCodeNonce` | Bytes (`12`) | Yes | Unique 96-bit CSPRNG nonce regenerated on every rotation. |
| `rotatedAt` | Timestamp (UTC) | Yes | Timestamp of most recent House Code initialization or rotation. |
| `rotatedByActorType` | Enum | Yes | `cohost_browser`, `api_token`, or `bootstrap`. |
| `rotatedByActorId` | UUIDv7 | No | Nullable `user_profiles.id` or `api_tokens.id` (`null` on initial bootstrap). |
| `rotatedByLabel` | String (`<= 80`) | Yes | Non-sensitive display name or API Token label snapshot (never email). |

### 2. Stateless Signed Tokens Governed by `GuestAccessPolicy` (Non-Persisted)
| Token Type | Compact Format & HKDF Subkey | Payload Fields | TTL & Validation Rules |
| :--- | :--- | :--- | :--- |
| **`GuestPassToken`** (`hb_guest_pass` cookie) | `gp1.<b64url(json)>.<b64url(mac)>` (`guest-pass`) | `{ v: 1, ep, iat, exp, src }` (`src` ∈ `"qr"`, `"invite"`, `"code"`) | `exp = iat + 86400` (`24h` hard cap); verifies MAC, `now < exp`, `exp - iat <= 86400`, `ep == current_access_epoch`. Zero PII. |
| **`InviteLinkToken`** (`/enter/invite?t=...`) | `inv1.<b64url(json)>.<b64url(mac)>` (`invite-link`) | `{ v: 1, ep, iat, exp }` | Default `86400s` (`24h`), strict `[3600, 604800]` (`[1h, 7d]`) (`REV-004 [D4]`); verifies MAC, `now < exp`, `exp - iat <= 604800`, `ep == current_access_epoch`. No per-link revocation; House Code rotation invalidates all. |
| **`RollingQrToken`** (`/enter/qr?t=<token>`) | `qr1.<b64url(json)>.<b64url(mac)>` (`rolling-qr`) | `{ v: 1, ep, dsid, iat, exp, cid }` | Concrete **`45m` (`2700s`) TTL** with **deterministic `1350s` (`22.5-minute` = `50%` TTL) bucket quantization**: `bucketId = Math.floor(nowUnix / 1350)`, `bucketStart = bucketId * 1350`, `iat = bucketStart`, `exp = bucketStart + 2700` (verifier ceiling `<= 3600s`, `ADR-002`). Canonical `redeemUrl = "${APP_ORIGIN}/enter/qr?t=${token}"`. Minted **solely** by active `PromotionDisplaySession`; redemption verifies MAC, `now < exp`, `ep == current_access_epoch`, **AND** `promotion_display_sessions[dsid]` is `Active`. Identical `iat`/`exp` across all slides in a deck preserves `CTR-006` `ETag` (`accessEpoch` + `bucketId`) stability for `304 Not Modified` across `30s` polls (`ADR-004`, `NFR-003`). |

### 3. `DisplayPairingCode` (`display_pairing_codes`)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | UUIDv7 | Yes | Immutable opaque primary identifier. |
| `codeHash` | Bytes (`32`) | Yes | Unique `SHA-256` of normalized 8-char uppercase unambiguous code (`XXXX-XXXX`, 32-char alphabet excluding `0, O, 1, I, L` → `40` bits entropy). |
| `pollSecretHash` | Bytes (`32`) | Yes | Unique `SHA-256` of `256-bit` CSPRNG `hb_pair_poll` cookie secret binding claim rights to the initiating TV/tablet browser (`ADR-002`). |
| `status` | Enum | Yes | `pending`, `approved`, `claimed`, or `expired`. |
| `displaySessionId` | UUIDv7 (FK) | No | Nullable reference to `promotion_display_sessions.id`, populated atomically on approval. |
| `handoffCiphertext` | Bytes | No | AES-256-GCM sealed one-time `display_token` (HKDF `pairing-handoff` subkey) stored only while `status = approved`; **immediately wiped to `null`** upon `claimed` or `expired`. |
| `handoffNonce` | Bytes (`12`) | No | Unique 96-bit nonce for `handoffCiphertext`; wiped to `null` upon `claimed` or `expired`. |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp. |
| `expiresAt` | Timestamp (UTC) | Yes | Fixed at `createdAt + 10 minutes` (`600s`, per `NFR-001`). |
| `approvedAt` / `claimedAt` | Timestamp (UTC) | No | Audit timestamps set on `approved` and `claimed` transitions. |

### 4. `PromotionDisplaySession` (`promotion_display_sessions`)
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | UUIDv7 | Yes | Immutable opaque primary identifier (referenced by `RollingQrToken.dsid`). |
| `tokenHash` | Bytes (`32`) | Yes | Unique `SHA-256` digest of `256-bit` CSPRNG `hb_display` cookie token. |
| `label` | String (`<= 80`) | No | Optional human-readable device name (e.g., `"Living Room TV"`). |
| `pairedByActorType` | Enum | Yes | `cohost_browser` or `api_token`. |
| `pairedByActorId` | UUIDv7 | No | Nullable `user_profiles.id` or `api_tokens.id`. |
| `pairedByLabel` | String (`<= 80`) | Yes | Non-sensitive display name or API Token label snapshot (never email). |
| `createdAt` | Timestamp (UTC) | Yes | Immutable pairing timestamp. |
| `lastCheckInAt` | Timestamp (UTC) | No | Nullable; initialized to **`null`** at pairing approval until the display's first successful `GET /api/v1/promotion/deck` check-in (`isCheckIn: true`), then written immediately on first check-in (`lastCheckInAt IS NULL`) and thereafter at most once every **`15 minutes` (`900s`)** via restart-safe conditional `WHERE` guard (`ADR-002`, `ADR-004`). Idle-expires when `now - COALESCE(lastCheckInAt, createdAt) > 30 days` (`2,592,000s`, `NFR-001`). |
| `revokedAt` | Timestamp (UTC) | No | Nullable; set immediately on individual revocation or revoke-all (including on `IdleExpired` rows). |
| `revokedReason` | Enum | No | Nullable `individual` or `revoke_all`. |
| `status` *(derived)* | Enum | Derived | `Revoked` (`revokedAt IS NOT NULL`), `IdleExpired` (`revokedAt IS NULL AND now - COALESCE(lastCheckInAt, createdAt) > 30d`), else `Active` (`revokedAt IS NULL AND now - COALESCE(lastCheckInAt, createdAt) <= 30d`). |

### 5. `ApiToken` (`api_tokens`) — `REV-004 [D1]`, `[D2]`, `[D3]`, `[D5]`
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :---: | :--- |
| `id` | UUIDv7 | Yes | Immutable opaque primary identifier. |
| `tokenPrefix` | String (`8`) | Yes | Random 8-char Base62 public identifier displayed masked as `hb_tok_<tokenPrefix>…` in `FLW-004` (`ADR-002`). |
| `tokenHash` | Bytes (`32`) | Yes | Unique `SHA-256` digest of the full 59-char raw token `hb_tok_<8-char-base62>_<43-char-base64url>` (`256-bit` CSPRNG secret). Raw token is returned **once** on creation and never persisted or logged (`REV-004 [D2]`). |
| `label` | String (`1..80`) | Yes | Required Co-Host-assigned descriptive label. |
| `scope` | Enum | Yes | Immutable `read`, `write`, or `admin` (**API Token Scope**). |
| `deploymentGen` | String (`1..64`) | Yes | Captured from `env.API_TOKEN_GENERATION` at creation; must equal current env value on every request (`REV-004 [D5]`). |
| `createdByUserId` | UUIDv7 (FK) | No | References `user_profiles.id` with **`ON DELETE SET NULL`** so guest/former-Co-Host profile purges (`DOM-001`, `REV-002 [D6]`) never lose token audit history (`ADR-002`). |
| `createdByDisplayName` | String (`1..120`) | Yes | Immutable snapshot of creating Co-Host's `displayName` at creation (never email). |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp. |
| `expiresAt` | Timestamp (UTC) | Yes | Required bounded expiry: default `createdAt + 90 days`, strict range `[createdAt + 1 hour, createdAt + 365 days]` (`[3600s, 31536000s]`). **No idle expiry** (`REV-004 [D1]`). |
| `lastUsedAt` | Timestamp (UTC) | No | Nullable (`null` until first authenticated request); written immediately on first use and thereafter throttled to at most once every **`5 minutes` (`300s`)** via restart-safe conditional `WHERE` guard (`REV-004 [D3]`, `ADR-004`). |
| `revokedAt` | Timestamp (UTC) | No | Nullable; set immediately on individual revoke, in-app revoke-all, CLI revoke-all, or startup reconciliation after `API_TOKEN_GENERATION` bump. |
| `revokedReason` | Enum | No | Nullable `individual`, `revoke_all`, `deployment_kill_switch`, or `cli_revoke_all`. |
| `status` *(derived)* | Enum | Derived | `Revoked` (`revokedAt IS NOT NULL OR deploymentGen != env.API_TOKEN_GENERATION`), `Expired` (`now >= expiresAt`), else `Active`. |
| `creatorIsFormerCoHost` *(derived)* | Boolean | Derived | **Never persisted.** `true` when `createdByUserId IS NULL` OR joined `user_profiles.verified_email` is `null` or not in `COHOST_ALLOWLIST`; renders non-sensitive `"Former Co-Host"` badge in `FLW-004` (`REV-004 [D5]`). |

### 6. Supporting Security & API Records (`ADR-004`)
- **`RateLimitBucket` (`rate_limit_buckets`):** `bucketKey` (String PK, e.g., `hc:<ip>`, `pair_approve:<actor>:<ip>`, `pair_create:<ip>`, `entry:<ip>`, `tok401:<ip>`), `count` (Integer), `windowStart` (Timestamp), `blockedUntil` (nullable Timestamp). Updated only on security-critical failures and pairing challenge creation (`tok401:<ip>` increments strictly when an `Authorization: Bearer` header is present); pruned opportunistically.
- **`IdempotencyRecord` (`idempotency_keys`):** Composite PK `(actorKey, idempotencyKey)`, `method`, `path`, `requestSha256`, `statusCode`, `responseBody` (JSON, never storing raw API Token secrets or plaintext House Codes), `expiresAt` (`createdAt + 24 hours`).

## Relationships & Cardinality
- `GuestAccessPolicy` **1 : 0..N** stateless `GuestPassToken`, `InviteLinkToken`, and `RollingQrToken` instances — Bound via `accessEpoch`; incrementing `accessEpoch` invalidates `100%` of prior tokens immediately.
- `DisplayPairingCode` **0..1 : 0..1** `PromotionDisplaySession` — Each approved Pairing Code mints at most one `PromotionDisplaySession`; single-use handoff secret is wiped on claim.
- `PromotionDisplaySession` **1 : 0..N** stateless `RollingQrToken` instances — Bound via `dsid`; revoking or idle-expiring the display session immediately invalidates `100%` of its outstanding Rolling QR Tokens.
- `UserProfile` (`DOM-001`) **0..1 : 0..N** `ApiToken` — Creator audit foreign key (`ON DELETE SET NULL`), paired with immutable `createdByDisplayName`.

## Business Invariants
1. **Idempotent Bootstrap, Atomic Access Epoch & Immediate Revocation (`NFR-001`, `ADR-001`, `ADR-002`):** Because `guest_access_policy` is excluded from portable backups and encrypted under `APP_SIGNING_SECRET`'s `house-code-aead` subkey, container startup idempotently bootstraps singleton row `id = 1` (`INSERT ... ON CONFLICT (id) DO NOTHING`, `accessEpoch = 1`, `rotatedByActorType = 'bootstrap'`, `rotatedByActorId = null`, `rotatedByLabel = 'System Bootstrap'`) with a CSPRNG unambiguous 8-character House Code (`XXXX-XXXX`, 32-char alphabet excluding `0, O, 1, I, L`) so fresh installs and backup restores never start with `0` rows, `503` errors, or a static default. Rotating the House Code requires `confirmEpochRotation: true` (`REV-004 [D6]`) and updates `houseCodeHash`, `houseCodeCiphertext`, `houseCodeNonce`, `rotatedAt`, and `accessEpoch = accessEpoch + 1` in one PostgreSQL transaction. Zero previously issued Guest Passes, Invite Links, or Rolling QR Tokens are accepted afterward, while Co-Host sessions, paired `PromotionDisplaySession`s, and `ApiToken`s remain active.
2. **Guest Pass Re-Redemption Rule (`REV-002 [D4]`):** Re-redeeming a valid `RollingQrToken`, `InviteLinkToken`, or `House Code` while the browser already holds an active `hb_guest_pass` **issues a fresh 24-hour Guest Pass** (`iat = now`, `exp = now + 86400`, `ep = current_access_epoch`, `src` updated to latest redemption method) rather than retaining the older expiry. If the caller already holds an allowlisted `COHOST_BROWSER` session (`hb_identity`), redemption **preserves the Co-Host session without issuing or downgrading to `hb_guest_pass`** (`ACT-001`, `FLW-002`).
3. **Invite Link Bounds & Non-Revocability (`NFR-001`, `REV-004 [D4]`):** `InviteLinkToken` TTL defaults to `86400s` (`24h`) and MUST lie strictly within `[3600s, 604800s]` (`[1h, 7d]`); values outside bounds are rejected (`422 VALIDATION_ERROR`, never clamped). Individual Invite Links cannot be revoked; rotating the House Code revokes all of them.
4. **Promotion Display Session Exclusivity, Deterministic QR Buckets & Auth-Before-Scope (`NFR-001`, `NFR-003`, `REV-002 [D5]`):** Only an `Active` `PromotionDisplaySession` (`revokedAt IS NULL AND now - COALESCE(lastCheckInAt, createdAt) <= 30d`) may render Promotion Mode or mint `RollingQrToken`s (`45m` TTL quantized to `1350s` / `22.5-minute` buckets: `bucketId = Math.floor(nowUnix / 1350)`, `iat = bucketId * 1350`, `exp = iat + 2700`, canonical `/enter/qr?t=<token>`). On Promotion Mode routes (`/promotion`, `GET /api/v1/promotion/deck`) and whenever `hb_display` is the sole browser credential on non-Promotion or gated media routes (`CTR-002`), session authenticity, `revokedAt IS NULL`, and `now - COALESCE(lastCheckInAt, createdAt) <= 30d` are evaluated **first** (`401 DISPLAY_SESSION_*` → clears `hb_display` and wipes display cache) **before** endpoint scope (`403 FORBIDDEN_SCOPE` → preserves cookie and does not wipe display cache).
5. **Single-Use Pairing Code & Handoff Wipe (`NFR-001`, `ADR-002`):** A `DisplayPairingCode` expires `10 minutes` after creation, can be approved at most once (atomic `WHERE status = 'pending' AND expires_at > NOW()`), and can be claimed at most once only by the browser holding the matching `hb_pair_poll` secret. Claiming immediately transitions status to `claimed` and wipes `handoffCiphertext` and `handoffNonce` to `null`.
6. **API Token Lifetime, Non-Reversible Storage & Browser-Only Creation (`REV-004 [D1]`, `[D2]`):** Every `ApiToken` has `expiresAt` strictly within `[createdAt + 1h, createdAt + 365d]` (`90d` default) and **no idle expiry**. Only `COHOST_BROWSER` may create, list, or revoke `ApiToken`s (no `API Token`—including `admin`—and no headless CLI bootstrap minting helper may create tokens). Only `SHA-256(raw_token)` is stored; raw secrets are shown once and never cached in `idempotency_keys`.
7. **Deployment-Level API Token Kill Switch & Creator Survival (`REV-004 [D5]`):** Every `ApiToken` request requires `revokedAt IS NULL`, `now < expiresAt`, AND `deploymentGen == env.API_TOKEN_GENERATION`. Changing `API_TOKEN_GENERATION` immediately invalidates `100%` of prior tokens (`0` requests accepted), and container startup marks prior-generation rows `revoked` (`revokedReason = 'deployment_kill_switch'`). Removing a creating Co-Host from `COHOST_ALLOWLIST` (or purging their `UserProfile` after Review removal) leaves their existing tokens active until explicitly revoked or expired, flagging them dynamically with `creatorIsFormerCoHost = true` (`"Former Co-Host"` badge) with zero email exposure.
8. **Zero-Delay Revocation Despite Throttled Usage Timestamps (`REV-004 [D3]`):** `lastUsedAt` (`5m` throttle) and `lastCheckInAt` (`15m` throttle) eliminate read-path write amplification, but revocation and expiry checks always evaluate authoritative `revokedAt`, `expiresAt`, `deploymentGen`, and `accessEpoch` state immediately (`0` accepted requests after revocation).
9. **Full Household Lockdown Composition (`NFR-001`, `ADR-002`):** Because `PromotionDisplaySession`s and `ApiToken`s survive House Code rotations—and revoking a `write`/`admin` `ApiToken` does not automatically revoke Invite Links it minted or displays it paired—full household lockdown requires: (1) rotate House Code, (2) revoke all displays, and (3) revoke all API Tokens (plus bump `COHOST_SESSION_GENERATION` if a Co-Host device is lost/stolen).

## State Machine

### 1. `GuestAccessPolicy` Lifecycle
```mermaid
stateDiagram-v2
    [*] --> Uninitialized : freshInstallOrBackupRestore()
    Uninitialized --> Active : bootstrapPolicy() [idempotent startup/post-restore, accessEpoch=1]
    Active --> Active : rotateHouseCode() [Co-Host or admin API Token, confirmEpochRotation=true]
```

### 2. `DisplayPairingCode` Lifecycle
```mermaid
stateDiagram-v2
    [*] --> Pending : createChallenge() [rate limit ok, TTL=10m]
    Pending --> Approved : approvePairing() [Co-Host or admin API Token, now < expiresAt]
    Pending --> Expired : ttlElapsed() [now >= expiresAt]
    Approved --> Claimed : claimDisplaySession() [valid hb_pair_poll, now < expiresAt]
    Approved --> Expired : ttlElapsed() [unclaimed at now >= expiresAt]
    Claimed --> [*]
    Expired --> [*]
```

### 3. `PromotionDisplaySession` Lifecycle
```mermaid
stateDiagram-v2
    [*] --> Active : approvePairing() [created with lastCheckInAt = null]
    Active --> Active : recordCheckIn() [lastCheckInAt is null or now - lastCheckInAt >= 15m]
    Active --> Revoked : revokeDisplay() / revokeAllDisplays() [Co-Host or admin API Token]
    Active --> IdleExpired : idleTimeout() [now - COALESCE(lastCheckInAt, createdAt) > 30d]
    IdleExpired --> Revoked : revokeDisplay() / revokeAllDisplays() [Co-Host or admin API Token]
    Revoked --> Revoked : revokeDisplay() [idempotent 200 alreadyRevoked=true]
    Revoked --> [*]
    IdleExpired --> [*]
```

### 4. `ApiToken` Lifecycle
```mermaid
stateDiagram-v2
    [*] --> Active : createApiToken() [COHOST_BROWSER only, TTL in 1h..365d]
    Active --> Active : recordLastUsed() [first use or now - lastUsedAt >= 5m]
    Active --> Revoked : revokeToken() / revokeAll() / killSwitch()
    Active --> Expired : ttlElapsed() [now >= expiresAt]
    Expired --> Revoked : revokeToken() / revokeAll() / killSwitch()
    Revoked --> Revoked : revokeToken() [idempotent 200 alreadyRevoked=true]
    Revoked --> [*]
    Expired --> [*]
```

## Transition Rules
| Entity | From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- | :--- |
| `GuestAccessPolicy` | `[*]` | `Uninitialized` | `freshInstallOrBackupRestore()` | Fresh database after schema migrations or immediately after portable backup restore (`guest_access_policy` is excluded from backups per `ADR-001` §6; `0` rows exist in `guest_access_policy`). |
| `GuestAccessPolicy` | `Uninitialized` | `Active` | `bootstrapPolicy()` | Idempotent container-startup / post-restore bootstrap (`INSERT ... ON CONFLICT (id) DO NOTHING`) requiring valid `APP_SIGNING_SECRET`. Inserts singleton `id = 1`, `accessEpoch = 1`, `rotatedByActorType = 'bootstrap'`, `rotatedByActorId = null`, `rotatedByLabel = 'System Bootstrap'`, and a CSPRNG unambiguous 8-char House Code (`XXXX-XXXX`) hashed with Argon2id/`scrypt` and encrypted with AES-256-GCM (`house-code-aead`). |
| `GuestAccessPolicy` | `Active` | `Active` | `rotateHouseCode()` | Caller is `COHOST_BROWSER` or `API_TOKEN (admin)`; `confirmEpochRotation: true` supplied (`409 CONFIRMATION_REQUIRED` otherwise); `houseCode` either omitted/`null` (server generates CSPRNG `XXXX-XXXX`) or `12..64` chars after trim/NFC/uppercase (`422 VALIDATION_ERROR` on whitespace-only or out-of-range strings). Atomically increments `accessEpoch = accessEpoch + 1`, rotates hash/ciphertext/nonce, and invalidates `100%` of prior Guest Passes, Invite Links, and Rolling QR Tokens. |
| `DisplayPairingCode` | `[*]` | `Pending` | `createChallenge()` | Client IP within DB rate limit (`<= 10 / 15m`). Generates 8-char unambiguous code + `256-bit` `hb_pair_poll` secret; sets `expiresAt = createdAt + 10m`. |
| `DisplayPairingCode` | `Pending` | `Approved` | `approvePairing()` | Caller is `COHOST_BROWSER` or `API_TOKEN (admin)`; caller/IP within failure rate limit (`<= 10 / 15m`); atomic `WHERE code_hash = ? AND status = 'pending' AND expires_at > NOW()`. Creates `PromotionDisplaySession` and seals one-time `display_token` in `handoffCiphertext`. |
| `DisplayPairingCode` | `Approved` | `Claimed` | `claimDisplaySession()` | Valid `hb_pair_poll` matching `pollSecretHash` AND `now < expiresAt` AND within claim-polling rate limit (`<= 30 req/min` per IP / `pollSecret`). Atomically sets `status = 'claimed'`, wipes `handoffCiphertext`/`handoffNonce` to `null`, clears `hb_pair_poll`, and sets persistent `hb_display` cookie. |
| `DisplayPairingCode` | `Pending` / `Approved` | `Expired` | `ttlElapsed()` | `now >= expiresAt` (`10m` elapsed). Clears `handoffCiphertext`/`handoffNonce` if previously approved; subsequent approvals/claims return `401 PAIRING_CODE_INVALID`. |
| `PromotionDisplaySession` | `[*]` | `Active` | `approvePairing()` | Created atomically with pairing approval (`lastCheckInAt = null`, `revokedAt = null`). |
| `PromotionDisplaySession` | `Active` | `Active` | `recordCheckIn()` | Triggered only on Promotion Deck check-in (`routePolicy.isCheckIn === true`): `revokedAt IS NULL` AND `now - COALESCE(lastCheckInAt, createdAt) <= 30d` AND (`lastCheckInAt IS NULL` OR `now - lastCheckInAt >= 15m`). Non-blocking conditional `UPDATE` sets `lastCheckInAt = now`. |
| `PromotionDisplaySession` | `Active` | `Revoked` | `revokeDisplay()` / `revokeAllDisplays()` | Caller is `COHOST_BROWSER` or `API_TOKEN (admin)`. Sets `revokedAt = now` and `revokedReason`; immediately rejects display (`401 DISPLAY_SESSION_REVOKED`) and `100%` of its minted `RollingQrToken`s. |
| `PromotionDisplaySession` | `IdleExpired` | `Revoked` | `revokeDisplay()` / `revokeAllDisplays()` | Caller is `COHOST_BROWSER` or `API_TOKEN (admin)` revoking an already idle-expired session (`revokedAt IS NULL AND now - COALESCE(lastCheckInAt, createdAt) > 30d`). Sets `revokedAt = now` and `revokedReason`, returning `200 OK` (`alreadyRevoked: false`); derived `status` transitions to `Revoked`. |
| `PromotionDisplaySession` | `Revoked` | `Revoked` | `revokeDisplay()` | Idempotent repeat revocation for existing revoked display ID; preserves original `revokedAt` and returns `200 OK` (`alreadyRevoked: true`). |
| `PromotionDisplaySession` | `Active` | `IdleExpired` | `idleTimeout()` | `revokedAt IS NULL` AND `now - COALESCE(lastCheckInAt, createdAt) > 30 days`. Rejects display (`401 DISPLAY_SESSION_EXPIRED`) and invalidates all minted `RollingQrToken`s. |
| `ApiToken` | `[*]` | `Active` | `createApiToken()` | Caller is **`COHOST_BROWSER` only** (`403 API_TOKEN_ACTION_FORBIDDEN` for any `API_TOKEN`); `label` `1..80` chars; `scope` ∈ `read`, `write`, `admin`; `expiresAt` within `[now + 1h, now + 365d]` (default `90d`). Captures `deploymentGen = env.API_TOKEN_GENERATION`, `createdByUserId`, and `createdByDisplayName`; stores `SHA-256` hash only. |
| `ApiToken` | `Active` | `Active` | `recordLastUsed()` | Valid active token AND (`lastUsedAt IS NULL` OR `now - lastUsedAt >= 5m`). Non-blocking conditional `UPDATE` sets `lastUsedAt = now`. |
| `ApiToken` | `Active` | `Revoked` | `revokeToken()` / `revokeAll()` / `killSwitch()` | Triggered by `COHOST_BROWSER` individual/all revoke (`DELETE /api/v1/tokens*`), CLI `homebar auth revoke-all-api-tokens`, or `deploymentGen != env.API_TOKEN_GENERATION` mismatch + startup reconciliation. Rejects `100%` of subsequent requests (`401 API_TOKEN_REVOKED`). |
| `ApiToken` | `Expired` | `Revoked` | `revokeToken()` / `revokeAll()` / `killSwitch()` | Triggered by `COHOST_BROWSER` (`DELETE /api/v1/tokens*`), CLI revoke-all, or `API_TOKEN_GENERATION` reconciliation on an already expired token (`revokedAt IS NULL AND now >= expiresAt`). Sets `revokedAt = now` and `revokedReason`, returning `200 OK` (`alreadyRevoked: false`); derived `status` transitions to `Revoked`. |
| `ApiToken` | `Revoked` | `Revoked` | `revokeToken()` | Idempotent repeat revocation for existing revoked token ID by `COHOST_BROWSER`; preserves original `revokedAt` and returns `200 OK` (`alreadyRevoked: true`). |
| `ApiToken` | `Active` | `Expired` | `ttlElapsed()` | `revokedAt IS NULL` AND `now >= expiresAt`. Rejects subsequent requests (`401 API_TOKEN_EXPIRED`). |
