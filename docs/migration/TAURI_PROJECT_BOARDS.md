# Tauri project boards — retained native interface

## Implemented source

The Tauri Studios surface now mounts a functional project-board interface through
the existing Rust-owned `library` bridge. It replaces the raw board-list response
with typed board, membership, task, shared-version and proposal controls. The
backend `project_board` contract and current workspace/member/author rules remain
authoritative; no new business service, privileged origin or native capability
is introduced.

The interface implements the existing15 actions: list, create, read, rename,
add/remove members, create/move/discard tasks, share/withdraw exact artifact
versions, delete boards, and propose/accept/dismiss replacements. Tasks retain
their server-assigned identity, assignee, due date and state. Private artifact
selection pages through the existing latest-version and version-history reads.

Every mutation has a separate explicit review of actor, workspace, board,
current board revision and requested change. Sharing includes the exact retained
artifact version and complete text. Acceptance requires the original author and
checks the new private artifact revision and exact accepted replacement. A board
snapshot is an atomic server result, not an invented historical command receipt.
The client checks the expected revision and operation-specific returned changes
before displaying confirmation. Reopening a board after an unconfirmed request
does not prove which request caused its current state.

The parser bounds projects to100, members to25, tasks to100, shared versions to20
and visible proposals to12, matching the backend. It rejects mixed scopes,
duplicate identities, unexpected fields, unrelated changed artifacts or proposal
results, and invalid selected versions. It does not duplicate backend membership,
revision admission or execution policy.

Visibility, disposal and workspace/session changes clear private content and
pending review. Request epochs prevent stale results from restoring it. A lost
mutation response remains unconfirmed and offers scoped recovery reads; the
client never retries the mutation automatically. Sharing changes access to saved
artifact content only and never transfers another user's credentials or grants.

## Source paths

- `native/desktop/src/project-board-contracts.ts`
- `native/desktop/src/workspace-projects.ts`
- `native/desktop/src/workspace.ts`

The two new modules are imported from the existing bundled desktop entrypoint;
no additional runtime dependency, packaging entry, Rust command or migration is
required. The frozen board snapshot is kept separate from the concurrent Tauri
Data Studio implementation.

## Remaining source and acceptance boundaries

Task dependency edges are a separate source contract prepared in migration028;
this unit does not pretend an assignee or task state defines a dependency.
SwiftUI and Compose already expose the existing board operations and will receive
the shared dependency extension with that contract. The Tauri Data Studio's CSV
profiling path is another separately integrated source increment.

Source is implemented. Runtime acceptance, native build/signing/distribution,
external activation and production deployment remain pending. No automated tests,
builds, lint, formatting/type checks, browser/database validation, migration replay,
manual CI operation or native activation was performed. No whole phase, AAI
follow-up or technology sprint is marked complete by this interface increment.
