# Python-first migration acceptance matrix

Checkpoint: accepted migration SHA eaba01c51f1160af0790e2350b6b4c30e750b73f. PR #49 stays draft. Verified means actual applicable checks passed for the accepted offline slice; full product requirements and production release gates are tracked separately.

| Workstream                              | Domain implementation | Database persistence | Private API     | Shared contracts | Application bridge | Frontend        | Security             | Unit tests           | Integration tests    | Browser tests        | Exact-head hosted CI | Migration integration | External release gates |
| --------------------------------------- | --------------------- | -------------------- | --------------- | ---------------- | ------------------ | --------------- | -------------------- | -------------------- | -------------------- | -------------------- | -------------------- | --------------------- | ---------------------- |
| M01 Organization activity               | Verified              | Verified             | Verified        | Verified         | Verified           | Verified        | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M02 Scoped usage                        | Verified              | Verified             | Verified        | Verified         | Verified           | Verified        | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M03 Durable provider health and gateway | Verified              | Verified             | Verified        | Verified         | Verified           | Not applicable  | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M04 Model Hub                           | Verified              | Verified             | Verified        | Verified         | Verified           | Verified        | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M05 Chat and model comparison           | Verified              | Verified             | Verified        | Verified         | Verified           | Verified        | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M06 Agent runtime                       | Implemented           | Implemented          | Implemented     | Implemented      | Implemented        | Implemented     | Verification pending | Verification pending | Verification pending | Verification pending | Verification pending | Not implemented       | Externally blocked     |
| M07 Tools and approvals                 | Not implemented       | Not implemented      | Not implemented | Not implemented  | Not implemented    | Not implemented | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented       | Externally blocked     |
| M08 Workers and recovery                | Verified              | Verified             | Not applicable  | Verified         | Not applicable     | Not applicable  | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M09 Knowledge and memory                | Verified              | Verified             | Verified        | Verified         | Verified           | Verified        | Verified             | Verified             | Verified             | Verified             | Verified             | Integrated            | Externally blocked     |
| M10 Multi-agent and workflows           | Not implemented       | Not implemented      | Not implemented | Not implemented  | Not implemented    | Not implemented | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented       | Externally blocked     |
| M11 Final acceptance                    | Not applicable        | Not applicable       | Not applicable  | Not applicable   | Not applicable     | Not applicable  | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented      | Not implemented       | Externally blocked     |

## Status notes

- M01/M02/M03: exact-head CI at the accepted gateway passed all four workflows, 714 Python tests, 309 web tests plus 16 dedicated provider HTTP tests, 36 browser tests and 279 pgTAP assertions. M03 frontend is not applicable because health storage and broker recovery are internal; user-facing usage/catalog belong to M02/M04.
- M04: read-only Model Hub #77 integrated and combined CI passed at #80. Favorites, custom configuration and endpoint controls remain incomplete.
- M05: #76 offline Chat/Compare integrated; 740 Python, 340 pgTAP, 321 main web + 16 provider HTTP, 39 browser passed on its exact head. M06 candidate awaits acceptance; M09 offline slice is integrated; historical PR #27 does not authorize unsafe provider bypass.
- M09: #75 integrated exact head eaba01c51f1160af0790e2350b6b4c30e750b73f; 747 Python, 321 web, 16 provider HTTP, 41 browser, 368 pgTAP; actual mixed-workload and retrieval provenance checks passed. Broader knowledge product requirements remain open.
- M08: private worker foundation integrated via #80, and used by #76. Artificial browser/public bridge not applicable; feature-specific acceptance tracked separately. Production workers disabled.
- M11: implementation-layer columns are not applicable to this cross-cutting acceptance workstream; all integrated features must be verified together.
- External release gates for every row: owner approval for production deployment or final Develop/main merge. M03/M04/M05/M06/M07/M08/M09/M10 additionally require separate approval for any real credential provisioning, live inference, production worker/automation activation or hosted data change; these are not required for offline architecture verification.

## Phase 07–21 product scope

These rows track the broader product mandate, not merely the accepted migration slices. All remain externally gated for production deployment and real inference/effects as applicable.

- Phase 07 Model Hub: Implementing. Read-only registry integrated #77; favorites and recent views #82 has recovered artifacts; application and combined reconciliation pending; custom endpoints/configuration and pricing provenance outstanding.
- Phase 08 Chat: Implementing. Durable synthetic Chat #76 integrated; organization and editing, attachments, export/sharing, retrieval/tools outstanding.
- Phase 09 Comparison: Implementing. Offline comparison #76 integrated; metrics, ratings, advisory and user-controlled synthesis outstanding.
- Phase 10 Agent Studio: Implementing. PR #74 now has versioned persistence, bounded synthetic execution, API/BFF and Studio candidate; actual database/worker integration passed, final artifact and browser acceptance pending.
- Phase 11 Tools and approvals: Not implemented. Versioned controlled registry, durable approvals, exact binding and UI missing.
- Phase 12 Knowledge and memory: Implementing. PR #75 offline application integrated; full formats, collections, retention and context integration incomplete.
- Phase 13 Multi-agent: Not implemented. Reuse integrated worker and pending agent runtime.
- Phase 14 Workflows: Not implemented. Durable orchestration, approvals and builder missing.
- Phase 15 Productivity studios: Not implemented. Research, coding, document and data verticals outstanding.
- Phase 16 Media studios: Not implemented. Capability-gated offline jobs, assets and UI outstanding.
- Phase 17 Local and hybrid AI: Not implemented. Validated local adapters and privacy-aware routing outstanding.
- Phase 18 Integrations and marketplace: Not implemented. OAuth, connector lifecycle, package validation and UI outstanding.
- Phase 19 Business analytics and billing: Implementing. Organization and scoped usage integrated; analytics, governance, budgets and billing abstractions outstanding.
- Phase 20 Desktop and mobile: Not implemented. Buildable Tauri, SwiftUI and Compose clients and native CI outstanding.
- Phase 21 Production readiness: Implementing. Existing CI and isolation controls verified for accepted slices; final combined acceptance and release gates outstanding.
