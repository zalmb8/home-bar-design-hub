---
id: DOM-002
type: dom
title: "Guest Access Policy, Display Sessions, and API Tokens"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [CMP-001]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-002, ADR-004]
  informed_by: [RFC-001]
---

# DOM-002: Guest Access Policy, Display Sessions, and API Tokens

## Overview
<!-- What business entity or aggregate this model represents. -->

## Logical Attributes
| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUID | Yes | Immutable primary identifier |
| `status` | Enum | Yes | See State Machine below |

## Relationships & Cardinality
- `EntityA` **1 : N** `EntityB` — <!-- Ownership or reference rule -->

## Business Invariants
<!-- Rules that must ALWAYS hold true, regardless of which endpoint or job mutates the data. -->
1.

## State Machine
```mermaid
stateDiagram-v2
    [*] --> Draft
    Draft --> Active : activate()
    Active --> Archived : archive()
    Archived --> [*]
```

## Transition Rules
| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| Draft | Active | activate() | All required fields populated |
