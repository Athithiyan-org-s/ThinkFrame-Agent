# AI Provider Gateway

Status: Binding Phase 06 Gemini-only BYOK scope under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md). Python owns AI gateway; Go/gRPC owns ingress.

The platform owns provider contracts, capability truth, access state, routing, policy, usage and errors. SDKs are transport helpers.

Gemini is the sole active hosted provider, using encrypted user-owned keys and independent strict-free eligibility. Other adapters, aggregators and arbitrary endpoints are disabled historical references, not active requirements. Local llama.cpp/PyTorch inference is a distinct Phase 17 route.

```mermaid
flowchart TD
 Feature[Chat / Compare / Agent / Media] --> UseCase[Use case]
 UseCase --> Policy[Capability + auth + budget]
 Policy --> Router[Model/provider router]
 Router --> Conn[Connection resolver]
 Conn --> Adapter[Provider adapter]
 Adapter --> SDK[Native SDK / AI SDK / REST]
 SDK --> API[Provider API]
 API --> Adapter
 Adapter --> Normalize[Normalized stream, usage, errors]
 Normalize --> Ledger[Usage ledger]
 Normalize --> Feature
```

The existing TypeScript adapters define compatibility behavior for the Python migration. Python owns new provider engine logic after contract, authorization and strict-free policy parity checks. The following TypeScript contracts document the original boundary.

```ts
type Capability = 'supported' | 'unsupported' | 'unknown' | 'beta';
type ModelCapabilities = {
  input: {
    text: boolean;
    image: boolean;
    audio: boolean;
    video: boolean;
    file: boolean;
  };
  output: { text: boolean; image: boolean; audio: boolean; video: boolean };
  tools: {
    functionCalling: Capability;
    parallel: Capability;
    strictSchema: Capability;
  };
  structuredOutput: Capability;
  streaming: Capability;
  contextWindow?: number;
  maxOutputTokens?: number;
  embeddings?: { dimensions?: number; modalities: string[] };
};
type ProviderEvent =
  | { type: 'text_delta'; text: string }
  | { type: 'reasoning_delta'; text?: string; opaque?: unknown }
  | {
      type: 'tool_call_delta';
      id: string;
      name: string;
      argumentsDelta: string;
    }
  | { type: 'tool_call'; id: string; name: string; arguments: unknown }
  | { type: 'usage'; usage: Usage }
  | { type: 'metadata'; data: Record<string, unknown> }
  | { type: 'finish'; reason: FinishReason }
  | { type: 'error'; error: NormalizedProviderError };
interface ProviderAdapter {
  validateConnection(c: ProviderConnection): Promise<ConnectionTestResult>;
  discoverModels?(c: ProviderConnection): Promise<ModelDiscoveryResult>;
  capabilitiesFor(
    model: string,
    c: ProviderConnection,
  ): Promise<ModelCapabilities>;
  generate(
    r: GenerateRequest,
    c: ProviderConnection,
  ): AsyncIterable<ProviderEvent>;
  embed?(r: EmbeddingRequest, c: ProviderConnection): Promise<EmbeddingResult>;
  generateImage?(r: ImageRequest, c: ProviderConnection): Promise<MediaJob>;
  transcribe?(r: AudioRequest, c: ProviderConnection): Promise<Transcript>;
  generateAudio?(r: AudioRequest, c: ProviderConnection): Promise<MediaJob>;
  generateVideo?(r: VideoRequest, c: ProviderConnection): Promise<MediaJob>;
}
```

Design only; modality methods optional.

Catalog: provider/model ID, display name, source, discovery timestamps/revision, availability/deprecation, capability schema/version, limits, pricing/currency/unit/effective date/source, connection access, tags/favorites and provider-options schema. States: discovered, manual, verified-access, unverified, restricted, disabled, deprecated, unavailable. Catalog presence ≠ access.

Gateway: authorize; resolve credentials server-side; validate access/capabilities; atomic budget reservation; validate options; route; normalize streaming; preserve safe metadata; record latency/request ID/usage/cost; classify errors (auth, quota, rate-limit, invalid, unsupported, unavailable, timeout, network, refusal, unknown); retry safe transient errors only; settle budget; redact.

SDK choices: AI SDK selectively for TS transport/stream/tool/UI; not capability/security authority. LiteLLM optional, not mandatory due Python proxy. Hosted gateway optional, never required for BYOK.

Usage events record provider/model/workspace/request/run, reported/estimated/unknown units, modality, pricing snapshot, decimal amount/currency, latency/retries/outcome/reservation. Unknown cost remains unknown.

MVP: two providers after credentials/API verification (OpenAI/Anthropic candidates); custom compatible endpoints only after SSRF protection; aggregators/local/media later. Encrypt keys server-side with versioning; validate custom endpoint against private/reserved IPs, DNS rebinding and redirects; validate options; tool calls independently policy-checked.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](../migration/CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.
