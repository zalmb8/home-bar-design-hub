## Summary

<!-- Briefly describe what changed and why. -->

## Entity IDs Touched

<!-- List created, updated, or retired entity IDs (e.g., CMP-001, ADR-002, REV-001) or leave as None. -->

- None

## Advisory Review (`REV`)

<!-- Link the resolving REV ID(s) when promoting entities to approved/ready/active/accepted, or leave as N/A. -->

- N/A

## Verification Checklist

- [ ] `make check` passes (validation, index freshness, Markdown lint, and checks/tests)
- [ ] `make check-diff` passes, or the `allow-approved-edit` label is applied with justification below
- [ ] `INDEX.md` and `.hub/graph.json` are up to date (`make index`)
- [ ] Any promoted `approved` or `ready` entity has no open `changes_requested` or `blocked` `REV`, and ideally a `resolved` `REV` with `verdict: approved` (`make validate-strict`)
- [ ] Any `resolved` `QST` has an `accepted` or `resolved` `ADR`, `SPK`, or `RFC` linked via `answers`

## `allow-approved-edit` Justification

<!-- Mandatory only when the `allow-approved-edit` label is applied to authorize an in-place edit to an approved/active/accepted entity. Leave as N/A otherwise. -->

N/A
