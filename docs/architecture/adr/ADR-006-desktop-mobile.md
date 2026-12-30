# ADR-006: Desktop and Mobile

Status: Mandatory target under [ADR-008](ADR-008-mandatory-polyglot-stack.md); implementation staged in Phase 20.

Target: Tauri desktop with TypeScript UI and narrow Rust bridge; native
Apple clients using Swift and SwiftUI; native Android clients using Kotlin
and Jetpack Compose. Preserve shared API contracts and accessibility
requirements across clients. The earlier React Native/Expo option is not
the target for new native work. Desktop and Apple native client scope must
be coordinated to avoid duplicate product effort.

Secure narrow commands and permissions; no generic shell or unrestricted
filesystem/network. Signing, store costs, native clients and release
verification remain deferred until the core API is stable.
