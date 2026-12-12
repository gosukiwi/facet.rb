# Post-patch pipelined JS interop over Spinel and WASI

Spinel compiles client components to WASI Wasm without CRuby's `js` gem or synchronous `externref` bindings, and `morphdom` patches the DOM after each Ruby turn. We chose a post-patch sequential JS interop queue with `globalThis` lookup, native `import()`, pipelined `FacetClientJsObject` handles, `ref` target operations, and cached `js.callback` wrappers so client components can call browser APIs and imported ES modules asynchronously.

## Considered options

- `ruby.wasm`: Rejected because Spinel compiles Ruby ahead of time to WASI Wasm rather than embedding the CRuby interpreter and its JS bindings.
- Synchronous handle-table proxy for every property read: Rejected because cross-boundary calls on every property read add overhead and cannot run against newly rendered DOM nodes before `morphdom` patches.

## Consequences

- Return values and property reads are asynchronous via `on_result:` and `on_error:`.
- Native RBX `on_*` events keep `FacetEvent` so handlers can read `value` and call `prevent_default` synchronously.
- Long-lived components should call `.dispose` on short-lived callback handles when they no longer need them.
