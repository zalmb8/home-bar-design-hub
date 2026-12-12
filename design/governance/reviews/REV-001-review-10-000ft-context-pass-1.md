---
id: REV-001
type: rev
title: "Review 10,000ft Context Pass 1"
altitude: context
status: resolved
verdict: changes_requested
owner: "@zalmb8"
updated: 2026-12-12
links:
  affects: [SYS-001, ACT-001, ACT-002, EXT-001, FLW-001, FLW-002, FLW-003]
  # informed_by: [SPK-001, ASM-001, QST-001, ADR-001]
---

# REV-001: Review 10,000ft Context Pass 1

## Review Summary
Pass 1 advisory review of the 10,000' Context tier (including `conceptual-domain.md`) evaluated against `glossary.md` and `NFR-001`–`NFR-004`. Overall, the scope boundaries, Guest Access model (Rolling QR Token, Invite Link, House Code kill switch), and Canonical Ingredient / Stocked Bottle inventory model are cohesive and well-structured. Two blockers (an undefined Promotion Mode kiosk authentication/revocation model and upstream `NFR-001`–`NFR-004` still in `draft` with minor drift) plus several workflow and moderation edge-case gaps should be resolved before locking the 10,000' view and moving to `02-logical/`.

## Blockers (Must Fix)
- **[B1] Undefined Promotion Mode Authentication & Revocation Model (`SYS-001`, `ACT-001`, `FLW-003`; upstream `glossary.md`, `conceptual-domain.md`, `NFR-001`, `NFR-003`):**
  - `SYS-001`, `ACT-001`, `FLW-003`, and `NFR-003` refer interchangeably to a "Co-Host / kiosk session" so TVs and tablets survive House Code rotations, but **Kiosk Session** (or Display Token) is never defined in `glossary.md` or `conceptual-domain.md` and has no rules or thresholds in `NFR-001`.
  - Using a full `ACT-001` Google Co-Host session on an unattended TV or shared bar tablet violates least privilege (physical access grants full admin write access) and introduces Smart TV Google OAuth sign-in friction. Conversely, a dedicated read-only kiosk credential needs an explicit scope (read Promotion Deck + gated Hero Photos + mint Rolling QR Tokens; zero admin writes), an unattended lifetime compatible with `NFR-003` (`>= 8 hours`), and an independent revocation mechanism (since House Code rotation intentionally preserves Promotion Mode displays).
  - Link alignment: if `FLW-003` authenticates directly against Google Identity on the TV/tablet, it is missing `consumes: [EXT-001]`; if a Co-Host pairs/mints a kiosk credential from `FLW-001` (or a dedicated admin flow), state that boundary explicitly. Recommend deciding directly or opening a `QST` before `02-logical/`.
- **[B2] Upstream Guardrails (`NFR-001`–`NFR-004`) Remain `draft` with `Stocked Bottle` Drift (`SYS-001`, `ACT-001`, `ACT-002`, `EXT-001`, `FLW-001`, `FLW-002`, `FLW-003`):**
  - Every `01-context/` entity links via `governed_by` to `NFR-001`–`NFR-004`, which are still `draft`. Under `upstream_must_be_live`, none of the 10,000' entities can transition to `approved` until those upstream NFRs are `active`.
  - `NFR-001` omits **Stocked Bottles** from Co-Host-mutated entities (and omits Kiosk Session rules per `[B1]`), and `NFR-004` (`updated: 2026-12-05`) omits **Stocked Bottles** from its data portability export list. Align `NFR-001` and `NFR-004` with the current domain model and activate all four NFRs before approving `01-context/`.

## Gaps & Inconsistencies
- **[G1] Incomplete Co-Host Flow Coverage & Pin-vs-Makeable Semantics (`FLW-001`, `FLW-003`, `SYS-001`, `conceptual-domain.md`):**
  - `FLW-001` mentions Review Moderation in its Trigger only—with no Happy-Path Outcome, Sequence Diagram step, or Failure Path—and omits Promotion Mode curation (pin/exclude overrides, rotation settings, kiosk pairing) entirely across all flows.
  - `FLW-001` drives inventory toggles, moderation, and House Code rotations that directly impact Promotion Mode freshness and continuity, yet omits `NFR-003` from `governed_by`.
  - Clarify whether pinning an **un-Makeable** Cocktail in Promotion Mode (`conceptual-domain.md` Rule 8) forces it onto the screen (and if so, whether the slide indicates it is currently out of stock) or only prioritizes/locks Makeable Cocktails. Consider splitting Guest Access, Review Moderation, and Promotion Mode administration into a dedicated `FLW-004` or expanding `FLW-001` symmetrically.
- **[G2] Review Authorship Drift, Hidden-Review Re-Submission Loophole, and Un-Makeable Reviews (`ACT-001`, `ACT-002`, `FLW-002`, `FLW-003`, `glossary.md`, `conceptual-domain.md`):**
  - `glossary.md` defines `Review` as submitted by a "Bar Guest" and `conceptual-domain.md`'s diagram only connects `Bar Guest -> Review`, whereas `ACT-001` and `conceptual-domain.md` prose allow Household Co-Hosts to submit and update their own Reviews. Align all docs and clarify whether Co-Host 4+ star reviews are eligible as **High-Rater Comments** in Promotion Mode.
  - Clarify the moderation/upsert interaction in `FLW-002`: if a Co-Host hides a guest's Review and the guest later edits/resubmits their Review for that Cocktail, does the edit remain hidden pending Co-Host un-hide (preventing a moderation bypass), or re-publish?
  - Align soft-hide vs. hard-delete: `conceptual-domain.md` Core Concepts models a visibility flag (`visible` or `hidden`), while Rule 4, `ACT-001`, and `SYS-001` mention both "hide or delete." State clearly whether both actions exist and how each affects re-submission.
  - State explicitly in `FLW-002` / `conceptual-domain.md` whether Bar Guests may submit or update Reviews on Cocktails that are not currently **Makeable** (e.g., via "Show All Cocktails").
- **[G3] Guest Pass / Google Auth Interaction & Gate-Bypass Edge Cases (`ACT-001`, `ACT-002`, `FLW-001`, `FLW-002`):**
  - Because `NFR-001` exposes Co-Host Google Sign-In on the locked House Code gate screen, `FLW-001` and `FLW-002` should document the failure path when a **non-allowlisted Bar Guest** signs into Google from the locked gate screen: they must remain locked behind the Guest Access gate until redeeming a Rolling QR Token, Invite Link, or House Code.
  - Clarify what happens when a Google-signed-in Bar Guest's 24-hour Guest Pass expires (or the House Code is rotated): does re-scanning a QR code restore review capability seamlessly without a second Google sign-in, or are both sessions cleared?
  - Confirm that when an authenticated Household Co-Host scans a Promotion Mode Rolling QR Token or opens an Invite Link (e.g., to test the TV), their Co-Host session is preserved rather than downgraded to a Guest Pass.
- **[G4] Unspecified Domain Edge Cases: Zero-Photo Cocktails, Last Stocked Bottle Deletion, and Stale QR Deep Links (`FLW-001`, `FLW-002`, `FLW-003`, `conceptual-domain.md`):**
  - `conceptual-domain.md` allows a Cocktail to have `0..N` photos. Clarify whether a Makeable Cocktail with **0 photos** is excluded from Promotion Mode or rendered with a styled fallback image.
  - State what happens to a Canonical Ingredient's `In Stock` / `Out of Stock` status when a Co-Host deletes its **last** Stocked Bottle (`conceptual-domain.md` Rule 2).
  - Clarify in `FLW-003` and `FLW-002` that cocktail slides deep-link to that specific Cocktail (while the standby screen deep-links to the Catalog Viewer), and specify the `FLW-002` fallback if a scanned Cocktail was deleted or became un-Makeable before page load.

## Suggestions (Non-Blocking)
- **[S1] Altitude Hygiene (`SYS-001`, `ACT-002`, `FLW-001`, `FLW-002`, `conceptual-domain.md`, `glossary.md`):** Trim HTTP/cookie mechanics (`HttpOnly` cookie, `Cache-Control: private`, `X-Robots-Tag: noindex, nofollow`, `401`/`403` status codes) from 10,000' context docs and `conceptual-domain.md` (and remove the concrete `/enter` path from `NFR-001`), keeping measurable security/caching rules in `NFR-001`/`NFR-002` and deferring transport/endpoint mechanics to `02-logical/` (`CTR`).
- **[S2] Rating Scale Precision & `EXT-001` OAuth Consent Mode (`SYS-001`, `EXT-001`, `glossary.md`, `conceptual-domain.md`):** Clarify whether `1–5 star rating (half-stars optional)` means 0.5-star increments are supported (`1.0`–`5.0` in `0.5` steps) or the choice is still TBD, so `02-logical/` doesn't guess. In `EXT-001` Operational Constraints, note that the Google OAuth consent screen should be published to Production (using non-sensitive `openid`/`profile`/`email` scopes, which require no Google app verification) to avoid Testing mode's 100-user cap and 7-day token expiry.
- **[S3] Tighten `SYS-001` Freshness Metric, `ACT-001` Links, & Brand Search Semantics (`SYS-001`, `ACT-001`, `FLW-002`):** In `SYS-001` Success Metrics, separate Catalog Viewer freshness (immediate on next load/refresh) from Promotion Mode background refresh (`<= 60 seconds`). Consider adding `NFR-002` to `ACT-001` `governed_by` (since Co-Hosts upload cocktail photos and toggle stock from phones at the bar). Note briefly whether brand-name search in `FLW-002` matches any Cocktail using that bottle's Canonical Ingredient (when in stock) as well as pinned-bottle recipes.

## Resolution Log
| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Resolved | Adopted Co-Host device pairing issuing persistent, strictly read-only **Promotion Display Sessions** (retiring "kiosk session"); revocable individually or all-at-once; survives House Code rotations; `FLW-003` does not consume `EXT-001`. Updated `glossary.md`, `conceptual-domain.md`, `NFR-001`, `NFR-003`, `SYS-001`, `ACT-001`, `FLW-003`. |
| B2 | Resolved | Synced `NFR-001` & `NFR-004` with `Stocked Bottles` (plus `NFR-001` gate/session/moderation clarifications & `/enter` cleanup, `NFR-002` mobile quick-actions & caching alignment, `NFR-003` title/filename alignment & revoked-session boundary, and `NFR-004` Promotion Mode export & secret exclusion); activated `NFR-001`–`NFR-004` (`status: active`) |
| G1 | Resolved | Split Co-Host flows into `FLW-001` (Cocktails, photos, inventory; added `NFR-003`) + new `FLW-004` (Guest Access, Review moderation, Promotion Mode overrides & Display Pairing/Revocation); locked Makeable-only pinning semantics across `glossary.md`, `conceptual-domain.md`, `SYS-001`, `FLW-003`, `FLW-004` |
| G2 | Resolved | Aligned Review authorship (`Bar Guest` and `Household Co-Host`, both eligible for ratings & 4+ star Promotion Mode High-Rater Comments), defined both soft-hide (stays hidden across guest edits until un-hidden per `NFR-001`) and hard-delete (allows fresh Review later), and allowed Reviews on un-Makeable Cocktails across `glossary.md`, `conceptual-domain.md`, `ACT-001`, `ACT-002`, `FLW-002`, `FLW-003`, `FLW-004` |
| G3 | Resolved | Documented non-allowlisted gate sign-in lock-out, returning-guest Google identity session persistence (blocked until fresh Guest Pass, seamless review restore on QR re-scan), and Co-Host session preservation on QR/Invite Link scan across `ACT-001`, `ACT-002`, `FLW-001`, `FLW-002`, `FLW-004` |
| G4 | Resolved | Excluded 0-photo Cocktails from Promotion Mode (placeholder in Catalog Viewer), defaulted Canonical Ingredient to `Out of Stock` when its last Stocked Bottle is deleted, and documented Cocktail vs. standby QR deep-links + un-Makeable/deleted fallbacks across `glossary.md`, `conceptual-domain.md`, `FLW-001`, `FLW-002`, `FLW-003`, `FLW-004` |
| S1 | Resolved | Trimmed HTTP/cookie/header mechanics (`HttpOnly`, `Cache-Control: private`, `X-Robots-Tag`, `401`/`403`, `/enter`) from `01-context/` and `glossary.md` prose while preserving measurable rules in `NFR-001` & `NFR-002` |
| S2 | Resolved | Locked rating scale to `1.0–5.0` stars in `0.5`-star increments across `glossary.md`, `conceptual-domain.md`, `SYS-001`, `ACT-002`, `FLW-002`; added Google OAuth Production consent screen note to `EXT-001` |
| S3 | Resolved | Split Catalog Viewer (immediate on load/refresh) vs. Promotion Mode (`<= 60s`) freshness in `SYS-001`, added `NFR-002` to `ACT-001`, and clarified in-stock brand-name search semantics (pinned + parent Canonical Ingredient) in `FLW-002` |
