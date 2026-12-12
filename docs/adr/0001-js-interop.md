# Post-patch pipelined JS interop over Spinel/WASI

Spinel compiles client components to WASI Wasm without CRuby's `js` gem or synchronous `externref` bindings, and `morphdom` patches the DOM after Ruby turns. We decided on a post-patch sequential JS interop queue with `globalThis` lookup, native `import()`, pipelined `FacetClientJsObject` handles, `ref.call`/`get`/`set`, and cached `js.callback` wrappers, enabling client components to interact seamlessly with browser APIs and imported JS modules asynchronously.

## Considered Options

- **ruby.wasm**: Rejected because Spinel compiles directly to WASI Wasm for performance and deployment constraints, lacking standard CRuby JS bindings.
- **Synchronous handle-table proxy for every property read**: Rejected due to prohibitive cross-boundary latency and blocking synchronous constraints over WASI Wasm.

## Consequences

- Callbacks and property reads are asynchronous via `on_result:` / `on_error:`.
- Native RBX `on_*` events keep `FacetEvent` for synchronous `prevent_default`.
- Long-lived components should `.dispose` callback handles if needed to release references.
