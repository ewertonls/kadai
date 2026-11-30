# KAD-056: board document v1

> **Milestone:** v0.2. **Owner task:** KAD-056. **Recorded:** 2026-11-25.

## 1. Location and identity

A board is a regular `.md` file beneath the effective `boards.root`, which defaults to `boards` under the effective `tasks.root`. Within that board root, its selector is its relative path, including subdirectories and the `.md` suffix. Use `/` separators, preserve filesystem spelling and compare paths according to filesystem rules. Changing the title preserves the selector. Moving or renaming the board changes it. With the default roots, `mvp.md` selects `tasks/boards/mvp.md`. With `--boards-root releases`, the same selector names `tasks/releases/mvp.md`.

A board declares `kadai: board` in its initial YAML frontmatter. Recognition uses the exact decoded discriminator value. Task discovery skips the entire board subtree. `tasks.exclude` applies only to the task inventory used for card lookup. Board discovery starts at the effective board root. A confirmed absent directory yields an empty board list. An unreadable directory makes discovery incomplete.

Direct selection, creation and recursive traversal respect the same physical boundaries. Check the path from the collection root, including ancestors of the board root. Skip `.kadai/`, `.git/`, nested Kadai projects and nested repositories. Follow the existing root-resolution rules and skip symlinks encountered inside the selected root. Board scans use the KAD-006 file and YAML limits. A scan covering both tasks and boards charges both inventories against the same aggregate scan limits. KAD-057 owns candidate classification and KAD-058 owns the board commands. [KAD-003](KAD-003-project-config-v1.md#6-task-and-board-discovery) · [KAD-006](KAD-006-yaml-compatibility-mutation-v1.md#4-parser-and-collection-resource-limits)

Discovery orders candidates by their board-root-relative paths and retains invalid and unsupported candidates with diagnostics. A malformed header is a board candidate only when the bounded parser can establish the top-level `kadai: board` marker. Read and resource failures that prevent classification make the inventory incomplete. [Discovery implementation](../../src/project/board_scan.odin)

## 2. Frontmatter and body

Use UTF-8 Markdown with an initial `---` line after an optional UTF-8 BOM. The header ends at the next exact `---` delimiter line. LF and CRLF are supported. The YAML root is a mapping with case-sensitive string keys. Duplicate YAML keys are errors. Text fields and list items use decoded scalar text, so an unquoted task ID `0001` keeps its leading zeros. Required fields and list items reject YAML null. This follows the task document envelope and YAML subset. [KAD-002](KAD-002-frontmatter-v1.md) · [KAD-006](KAD-006-yaml-compatibility-mutation-v1.md)

| Key | Required | Contract |
| --- | --- | --- |
| `kadai` | Yes | String with the exact value `board`. |
| `schema_version` | No | Positive integer. Missing or null means `1`. New boards write `schema_version: 1` explicitly. |
| `title` | Yes | Nonblank, single-line Unicode string, following the task title rules in KAD-002. |
| `columns` | Yes | Nonempty ordered sequence of distinct status slugs in the effective configuration. |
| `tasks` | Yes | Ordered sequence of syntactically valid, distinct task ID references. `tasks: []` is valid. Section 3 resolves these references in the effective collection. |

These are the complete v1 keys. Other top-level keys are errors. All v1 boards are manual, with membership explicitly listed in `tasks`. Recognize boards with an unrecognized positive version as unsupported. Leave their version-specific fields uninterpreted and their source intact.

Each column names one exact, case-sensitive status slug, including configured custom statuses. Two statuses in the same canonical category may appear as separate columns. If the board declares `review`, a task with `status: review` goes there even when `review` maps to `in_progress` in `.kadai.yaml`. If it omits `review`, the task goes to **Sem coluna**, even if `in_progress` is present.

Task references use the existing task ID syntax and ASCII case-insensitive comparison. `T-005` and `t-005` in one `tasks` sequence are duplicates. Preserve the spelling of stored references. Each board has its own membership and order. [KAD-004](KAD-004-task-identity-v1.md)

The Markdown body after the closing delimiter is optional and unrestricted. Column and membership edits preserve the body byte for byte, along with unrelated source bytes, under the source-preserving mutation rules in KAD-006. If a safe edit is unavailable, the file stays intact.

## 3. Projection and diagnostics

Given a valid board and a complete task inventory:

1. Create the columns in `columns` order, including empty columns.
2. Visit references in `tasks` order. For each reference that resolves to an ordinary, schema-valid task, use the task's current declared `status` and display its ID as spelled in the task file. Append the card to the column with the exact matching slug.
3. If a resolved task has a valid status omitted from `columns`, append it to **Sem coluna**. Show this group after the declared columns only when it has cards. Cards in it retain their relative order from `tasks` and show their actual status. The group is derived for display.

An unresolved reference produces a diagnostic and no card. This includes missing or ambiguous IDs, unsupported task schemas, and diagnostic-only tasks such as a task with a missing or invalid `status`. Keep the reference in the file for correction and continue projecting the other references. A graph diagnostic on an otherwise schema-valid task leaves its card eligible, as in ordinary task listings. A complete task inventory is required for normal projection and missing-ID diagnostics. [KAD-003](KAD-003-project-config-v1.md#6-task-and-board-discovery) · [KAD-006](KAD-006-yaml-compatibility-mutation-v1.md)

An invalid board definition, such as an unknown or repeated column or a malformed or duplicate task ID, produces a board diagnostic instead of a normal projection. Diagnostics identify the board path and the offending field or reference when known. Reads and validation leave source files intact.

## 4. Membership, order and status edits

- Adding a card appends the ID as spelled in the task file to `tasks` in the selected board. The ID must resolve to an ordinary task and be absent from that board by the existing ID comparison rule. A task with a valid status omitted from the board can be added and appears under **Sem coluna**.
- Reordering moves one reference to the requested position in the board's full `tasks` sequence. Before or after another card means immediately adjacent to that reference in the full sequence, including entries with other statuses. Every other reference retains its relative order.
- Removing a card locates its reference in `tasks` by ASCII-folded ID, even when the target is missing, invalid or ambiguous. Removing the last entry leaves an empty sequence. Removing a card changes only the selected board. Removing a board deletes only its own file.
- Moving a card between columns requires an existing member that resolves uniquely to a valid task and a destination in `columns`. Apply the task's ordinary status transition to the exact destination slug, including the prerequisite check for entering the `done` category. A status change alone writes only the task file. Recheck membership, the destination and task eligibility under the collection's writer coordination before applying the change. [Task transitions](KAD-002-frontmatter-v1.md#5-dependency-readiness-and-status-invariants)

Renaming the task file preserves its board membership. Deleting the task, including through `remove --detach`, leaves its ID in each board for diagnosis or explicit removal. Restoring a valid task with that ID makes it visible in its stored position on the next read. The existing deletion and detach checks concern `parent` and `depends_on`. [Task deletion](KAD-005-hierarchy-dependencies-v1.md#7-deletion-and-inbound-references)

A manual task ID change leaves references as written. In a future explicit collision repair, include ambiguous board references from the selected board root in the preview and require a target choice for each occurrence. [Collision repair](KAD-004-task-identity-v1.md#6-explicit-reference-aware-repair)

### Writing and recovering board files

Board file writes use the collection's existing coordination, conflict checks and recovery journal. Create requires a vacant destination. Ordinary edit and removal require a valid v1 board at the selected path. Task status updates continue through the task writer.

Recovery checks board operations using board path and document rules. It uses the recorded path relative to `tasks.root` (for example, `boards/mvp.md`) and verifies the expected content, file identity or absence and supported metadata. A root change that makes that recorded path ineligible yields a conflict. [Storage and recovery](../development/storage.md#coordination-and-restart)

## 5. Acceptance examples

Use the default roots and this `.kadai.yaml`:

```yaml
statuses:
  review: in_progress
```

Create `tasks/boards/mvp.md`:

```markdown
---
kadai: board
schema_version: 1
title: Entrega do MVP
columns:
  - todo
  - in_progress
  - review
  - done
tasks:
  - T-005
  - T-001
  - T-003
  - T-008
---

# Entrega do MVP

Seleção de tarefas para a primeira entrega ao time de edição.
```

Create a second board at `tasks/boards/editor.md`:

```markdown
---
kadai: board
schema_version: 1
title: Editing team
columns: [review, in_progress]
tasks: [t-003, T-001, T-005]
---
```

Create one schema-valid task file per ID. Initially `T-001` is `todo`, `T-003` and `T-005` are `in_progress`, and `T-008` is `review`. In the table, each list shows the cards from top to bottom. Edits are cumulative through the removal row. The remaining cases each start from the initial files.

| Change | `mvp.md` | `editor.md` |
| --- | --- | --- |
| Initial read | `todo` [T-001], `in_progress` [T-005, T-003], `review` [T-008], `done` [] | `review` [], `in_progress` [T-003, T-005], **Sem coluna** [T-001 (`todo`)] |
| Manually change only `T-001` to `in_progress` | `todo` [], `in_progress` [T-005, T-001, T-003], `review` [T-008], `done` [] | `review` [], `in_progress` [T-003, T-001, T-005] |
| Manually change only `T-005` to `canceled` | `todo` [], `in_progress` [T-001, T-003], `review` [T-008], `done` [], **Sem coluna** [T-005 (`canceled`)] | `review` [], `in_progress` [T-003, T-001], **Sem coluna** [T-005 (`canceled`)] |
| Remove `T-005` from `mvp.md` | `todo` [], `in_progress` [T-001, T-003], `review` [T-008], `done` []. The body's bytes are preserved. | Same projection and file bytes as before removal. The `T-005` task file also retains its bytes. |
| Move `T-001` to `review` from `mvp.md` | `todo` [], `in_progress` [T-005, T-003], `review` [T-001, T-008], `done` []. The task now declares `status: review`. | `review` [T-001], `in_progress` [T-003, T-005]. |
| Append `t-005` to the initial `mvp.md` list | Duplicate ID diagnostic. No normal projection. | Initial projection. |
| Append missing `T-999` to the initial `mvp.md` list and manually set `T-008` to unconfigured `qa` | `todo` [T-001], `in_progress` [T-005, T-003], `review` [], `done` []. Report both unresolved references and preserve both in the file. | Initial projection. |
| Put `T-003` immediately after `T-005` in `mvp.md`, then set `T-001` to `in_progress` | Stored `tasks` is `[T-005, T-003, T-001, T-008]`. The `in_progress` column shows [T-005, T-003, T-001]. | `in_progress` shows [T-003, T-001, T-005]. |
| Try to move `T-008` to `in_progress` from `editor.md` | `T-008` still has `status: review`. | Reject the move because `T-008` is absent from `tasks`. |
| Delete the `T-003` task file, then restore its original bytes | While absent, report `T-003` and show only T-005 in `in_progress`. After restoration show [T-005, T-003]. | While absent, report the stored `t-003` reference. After restoration show [T-003, T-005] in `in_progress`. |
