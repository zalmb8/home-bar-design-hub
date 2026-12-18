---
id: DOM-003
type: dom
title: "Cocktail, Recipe, and Photo Gallery"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [CMP-002]
  governed_by: [NFR-002, NFR-003, NFR-004, ADR-001, ADR-003]
---

# DOM-003: Cocktail, Recipe, and Photo Gallery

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
