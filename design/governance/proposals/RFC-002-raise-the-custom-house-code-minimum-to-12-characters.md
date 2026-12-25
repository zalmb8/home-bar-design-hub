---
id: RFC-002
type: rfc
title: "Raise the Custom House Code Minimum to 12 Characters"
altitude: logical
status: accepted
owner: "@zalmb8"
updated: 2026-12-24
links:
  affects: [CTR-002, DOM-002]
---

# RFC-002: Raise the Custom House Code Minimum to 12 Characters

## Problem Statement
`CTR-002` and `DOM-002` let a **Household Co-Host** or an `admin`-scoped **API Client** set a custom **House Code** of `6..64` characters. Wrong guesses are limited per client address (`ADR-004` Section 3.2), but someone who can guess from many addresses gets that limit many times over. Short custom codes are the easiest to guess that way.

The maintainer chose a 12-character minimum in `home-bar` issue #128. When this was proposed, the approved documents and the accepted `ADR-002` still said 6.

## Proposed Design
1. **Setting a code:** a custom **House Code** must be `12..64` characters after trimming, NFC normalization and uppercasing. Anything else returns `422 VALIDATION_ERROR`, as today.
2. **Unlocking:** no change. The minimum is not checked at unlock, so an existing shorter code works until it is next rotated.
3. **Generated codes:** no change. The server still generates `XXXX-XXXX` codes, which are random and are not subject to the custom minimum.
4. **Guidance:** the rotation screen advises against codes that are easy to guess, such as a cocktail name and a year.

## Alternatives Considered
1. **Keep 6 characters:** no extra typing for guests, but short words stay valid.
2. **Allow generated codes only:** the strongest option, but removes the choice of a memorable code.
3. **Limit wrong guesses across all clients:** also covers longer codes, but an attack could lock out real guests. This is a separate open question in `home-bar` issue #126, and either choice there works with this proposal.

## Risks & Open Questions
- **Predictable long codes:** length alone does not prevent these. `NEGRONI-2026` is exactly 12 characters. The on-screen guidance is the only safeguard.
- **API Clients:** an `admin`-scoped client that sets codes of 6 to 11 characters will start receiving `422 VALIDATION_ERROR`.
- **Re-entering a generated code:** a generated code is 9 characters with its dash, so typing one in as a custom code is rejected.

## Migration / Rollout Impact
No data migration is needed, and no **Guest Pass** or existing code is affected.

Once this proposal is accepted, amend the approved documents on a dedicated PR with the `allow-approved-edit` label, adding `informed_by: [RFC-002]` to each:

- **`CTR-002`:** change `6..64` to `12..64` and `< 6` to `< 12` in the rotation request and the `VALIDATION_ERROR` row, and replace the `VESPER-42` examples, which would no longer be valid.
- **`DOM-002`:** change `6..64` to `12..64` for the `rotateHouseCode()` transition. In the `houseCodeHash` row, note that codes set earlier may be shorter.
- **`ADR-002`:** change the stated minimum from 6 to 12 characters.
- **`VER-002`:** replace the `VESPER-42` code in `T18` with one of at least 12 characters.

`STR-007`, `STR-010` and `STR-012` are `done` and stay as historical records.
