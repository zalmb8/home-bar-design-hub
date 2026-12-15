---
id: RFC-001
type: rfc
title: "Programmatic API and API Client Access"
altitude: foundation
status: accepted
owner: "@zalmb8"
updated: 2026-12-14
links:
  affects: [NFR-001, NFR-002, NFR-004, SYS-001, ACT-001, ACT-002, EXT-001, FLW-001, FLW-002, FLW-003, FLW-004]
---

# RFC-001: Programmatic API and API Client Access

## Problem Statement
The approved Foundations (`NFR-001`, `NFR-004`) and 10,000' Context (`SYS-001`, `ACT-001`, `ACT-002`, `FLW-001`–`FLW-004`) model only browser-based human visitors (**Household Co-Hosts** via Google OAuth and **Bar Guests** via `Guest Pass`) and paired **Promotion Mode** displays (**Promotion Display Sessions**).

`NFR-001` currently requires:
- Every read endpoint and gated Cocktail Photo route to authenticate with a `Guest Pass`, a `Household Co-Host` browser session, or a `Promotion Display Session`.
- Every write operation to authenticate via Google Identity (`EXT-001`).

This blocks first-class programmatic integrations—such as personal AI agents bootstrapping recipes or querying On-Hand Inventory, CLI scripts, Shortcuts, or home-automation tools—because programmatic clients cannot complete an interactive Google OAuth browser flow or hold a 24-hour browser `HttpOnly` Guest Pass. Introducing programmatic access is a foundation- and context-altitude change: it modifies `NFR-001` and `NFR-004` guardrails, adds a new actor (`ACT-003: API Client`) and trust boundary, and extends Co-Host administration (`FLW-004`) with a new programmatic flow (`FLW-005`).

## Proposed Design

### 1. New Actor & Glossary Terms
Add three canonical terms to `design/00-foundations/glossary.md` and introduce **`ACT-003: API Client`** under `design/01-context/actors/`:
- **API Client (`ACT-003`):** A trusted, non-browser programmatic caller (such as a personal AI agent, CLI script, home automation integration, or Shortcut) operated by the household and authorized by a Co-Host-issued **API Token**.
- **API Token:** A labeled, explicitly scoped programmatic credential created by an authenticated **Household Co-Host** (`ACT-001`) via their browser session. It authenticates **API Client** calls without Google OAuth (`EXT-001`) or a **Guest Pass**, has a bounded maximum lifetime (never unlimited; exact cap decided by an `ADR` during `02-logical/`), survives **House Code** rotations, and remains valid until it expires or is revoked (individually, all-at-once in-app, or via a deployment-level kill switch).
- **API Token Scope:** The explicit authorization tier bound to an **API Token** at creation time—`read`, `write`, or `admin`—enforced server-side on every request.

### 2. Scope Tiers & Capability Boundaries
Each `API Token` carries one scope tier (each higher tier includes the capabilities of lower tiers):

| Scope Tier | Permitted Capabilities |
| :--- | :--- |
| **`read`** | Read the Cocktail catalog, Makeable status, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, current Promotion Mode Settings (pin/exclude overrides and rotation defaults), visible Reviews, Aggregate Ratings, and gated Cocktail Photos (and thumbnails/display variants). Cannot read hidden Reviews, paired Promotion Display Sessions, or the active House Code. |
| **`write`** | All `read` capabilities, plus curating Cocktails and Recipe Items (create/edit), uploading, managing, and deleting Cocktail Photos (including Hero Photo designation), creating, editing, deleting (when unreferenced/unpinned), and toggling `In Stock` / `Out of Stock` on Canonical Ingredients and Stocked Bottles, updating Promotion Mode Settings (pin/exclude overrides and rotation defaults), and generating expiring Invite Links (within the `24h` default / `7d` max `NFR-001` bounds). |
| **`admin`** | All `write` capabilities, plus full Co-Host operational parity for sensitive reads, destructive actions, and access control: reading hidden Reviews and moderating Reviews (soft-hide, un-hide, and hard-delete), deleting Cocktails (permanently removing attached photos and Reviews), viewing and rotating the active House Code, and listing, approving, or revoking Promotion Display Sessions. |

### 3. Explicit Trust-Boundary Guardrails (`NFR-001` & `NFR-004`)
Even at the highest (`admin`) scope, every `API Token` is subject to four hard guardrails:
1. **No Self-Minting or Token Management via API Token:** Only a Google-authenticated Household Co-Host browser session (`ACT-001`) may create, list, or revoke `API Token`s. An `API Token` (including `admin`) can never create new tokens or revoke tokens, preventing silent persistence if a client credential leaks.
2. **No Promotion Mode Rendering or Rolling QR Token Minting:** Consistent with `REV-002 [B2]` and Co-Host browser sessions, only a paired **Promotion Display Session** may render Promotion Mode or mint Rolling QR Tokens. `API Token`s are `100%` rejected on those endpoints (while `admin` tokens may still pair/revoke displays and manage Promotion Mode Settings).
3. **No Review Submission as an Author:** Because every Review is tied to a Google-authenticated `User Profile` (display name and Home Bar-held Google avatar copy), `API Token`s cannot create, edit, or self-delete Reviews as a reviewer. (`read`+ may read visible Reviews; `admin` may moderate or hard-delete Reviews.)
4. **Privacy, Allowlist, Lifecycle, and Portability Invariants:**
   - API responses never expose guest email addresses or raw OAuth tokens (`0` occurrences).
   - `API Token`s cannot modify the deployment-configuration Co-Host allowlist.
   - Every `API Token` has a **bounded maximum lifetime** (never unlimited; the cap is set in `ADR-002` during `02-logical/`, with optional shorter expiry at creation) and tracks last-used timestamp for Co-Host visibility.
   - If a Co-Host is removed from the deployment allowlist, existing `API Token`s they created remain active until a remaining Co-Host revokes them or they expire (mirroring Promotion Display Sessions in `FLW-004`).
   - Revoking an individual `API Token`, revoking all tokens in-app, or invoking the **deployment-level "revoke all API tokens" kill switch** takes effect immediately (`0` requests accepted afterward).
   - Because `API Token`s survive House Code rotations (preventing routine party-code rotations from breaking household automations), **full household lockdown** becomes: **rotate the House Code + revoke all Promotion Displays + revoke all API Tokens**.
   - Under `NFR-004`, portable backups/exports explicitly exclude `API Token` secrets and hashes alongside House Code secrets, OAuth tokens, and Promotion Display Session credentials.

### 4. New & Updated Context Flows
- **Update `FLW-004`** (*Manage Guest Access, Moderation, and Promotion Displays*): Add a Co-Host branch for creating labeled, scoped `API Token`s (secret displayed once at creation), viewing active tokens (label, scope, expiry, last-used), and revoking tokens individually or all-at-once, plus updating the full-lockdown and lost-device failure rows.
- **Add `FLW-005`** (*Access Home Bar via Programmatic API*): End-to-end context flow involving `ACT-003` (`API Client`), documenting server-side token validation, scope enforcement (`read` / `write` / `admin`), immediate revocation handling, rate-limiting/failure paths, and propagation of curated inventory/cocktail/moderation updates to Catalog Viewer (`FLW-002`) and Promotion Mode displays (`FLW-003`, `<= 60s` per `NFR-003`).

## Alternatives Considered
1. **AI-Agent-Only Actor & Narrow Curation Scope:** Modeling a narrower "Personal AI Agent" actor limited strictly to read + inventory/recipe curation would prevent reusing the same mechanism for household CLI tools, backups, Shortcuts, or administrative automations without reopening `00-foundations/` again. A general `API Client` with explicit `read` / `write` / `admin` scopes keeps least-privilege available for routine agents (issue a `read` or `write` token) while supporting full operational automation when explicitly granted `admin`.
2. **Static Deployment-Config API Keys Only (No In-App Token UI):** Managing static keys solely in environment variables avoids an in-app management surface, but makes per-client scoping, labeling, last-used auditing, and quick revocation from a phone impossible without redeploying. In-app Co-Host-managed tokens plus a deployment-level revoke-all kill switch combine everyday convenience with emergency recovery.
3. **Allowing `admin` Tokens to Mint Tokens or Submit Reviews:** Permitting self-minting creates an escalation/persistence risk if an automated client is compromised; permitting Review authorship without a Google `User Profile` breaks `conceptual-domain.md` Rule 3 and Promotion Mode avatar attribution. Both are cleanly excluded at the foundation/context boundary.
4. **Applying `RFC-001` via Pure Supersession (Path A) vs. Targeted Amendment (Path B):** Because all seven existing `01-context/` entities (`ACT-001`, `ACT-002`, `EXT-001`, `FLW-001`–`FLW-004`) depend on `NFR-001` (and four on `NFR-004`), retiring `NFR-001` and `NFR-004` as `deprecated` would force superseding all seven dependent context docs under `no_dependency_on_inactive` solely to swap frontmatter links. Targeted amendment under `allow-approved-edit` preserves clean, stable IDs going into `02-logical/` while keeping full governance traceability in `RFC-001` and `REV-003`.

## Risks & Open Questions
- **High-Privilege Token Leakage (`admin` scope):** An `admin`-scoped token can delete Cocktails, hard-delete Reviews, rotate the House Code, or pair Promotion Displays. Mitigated by least-privilege scoping (`read` and `write` tiers for routine clients), disallowing self-minting of new tokens, bounded maximum lifetimes, last-used visibility, individual/all-at-once revocation in-app, and a deployment-level revoke-all kill switch.
- **Deferred to `02-logical/` (per v0.2.0 Altitude Filter):** Exact HTTP authentication mechanism (e.g., `Authorization: Bearer ...`), token prefix/format and server-side hashing, exact maximum lifetime cap and optional idle expiry (`ADR-002`), rate-limit quotas and error codes (`ADR-004`, `CTR-002`), OpenAPI/schema ergonomics (`ADR-004`), and whether a one-time deployment/CLI bootstrap helper can mint an initial token (`ADR-002`).

## Migration / Rollout Impact
Once `RFC-001` is moved to `status: accepted`, apply the changes on a dedicated PR using **Path B** (`allow-approved-edit` PR label; locally `make check-diff ALLOW=1`):
- **Foundations (`00-foundations/`):**
  - Update `design/00-foundations/glossary.md` with **API Client**, **API Token**, and **API Token Scope**, and align existing definitions and full-lockdown references.
  - Amend `NFR-001` (`informed_by: [RFC-001]`) with `API Token` read/write/admin rules, scope enforcement, the four trust-boundary guardrails, bounded lifetime, immediate revocation, transitive revocation caveat, deployment-level revoke-all kill switch, and updated measurable thresholds.
  - Amend `NFR-002` (`informed_by: [RFC-001]`) to include valid `API Token`s in gated media delivery and acknowledge authorized programmatic photo uploads (while still excluding guest uploads).
  - Amend `NFR-004` (`informed_by: [RFC-001]`) to exclude `API Token` secrets/hashes from portable exports.
- **10,000' Context (`01-context/`):**
  - Revise `SYS-001` in place (`informed_by: [RFC-001]`) to add programmatic API access and `ACT-003` to purpose, system boundaries, and context diagram.
  - Update `design/01-context/conceptual-domain.md` to add **API Token**, wire its scoped relationships, and align Core Concepts and Guest Access / full-lockdown invariants.
  - Amend `ACT-001`, `ACT-002`, `EXT-001`, `FLW-001`, `FLW-002`, `FLW-003`, and `FLW-004` (`informed_by: [RFC-001]`) so token management, gated reads, display pairing/revocation, moderation, and outage behavior stay consistent across every context entity.
  - Create **`ACT-003`** (*API Client*, `parent: [SYS-001]`, `informed_by: [RFC-001]`) and **`FLW-005`** (*Access Home Bar via Programmatic API*, `parent: [SYS-001]`, `involves: [ACT-003]`, `informed_by: [RFC-001]`).
- **Verification & Logical Design Resumption:**
  - Run altitude-matched advisory reviews **`REV-003`** (`altitude: foundation`, affecting `RFC-001`, `NFR-001`, `NFR-002`, `NFR-004`) and **`REV-004`** (`altitude: context`, affecting `SYS-001`, `ACT-001`–`ACT-003`, `EXT-001`, `FLW-001`–`FLW-005`) until both reach `verdict: approved` and `status: resolved`.
  - Verify with `make index`, `make validate-strict`, `make check`, and `make check-diff ALLOW=1`.
  - Update `docs/logical-design-plan.md` to fold `API Token` auth and programmatic API ergonomics into Wave 1 (`ADR-002`, `ADR-004`) and Wave 2 (`CMP-001`, `CTR-002`, `DOM-002`, and domain `CTR`s), then begin `02-logical/`.
