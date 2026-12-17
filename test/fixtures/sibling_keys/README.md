# Sibling keys browser regression

This fixture exercises sibling keys in a real browser: keyed HTML reordering
preserves focus and input value, keyed client component reordering preserves
instance state, changing a key unmounts and remounts the component, keyed
multi-root local components move and replace all roots together, and duplicate
keys warn through `console.warn` only in development builds.

From this directory, with the pinned Spinel and WASI toolchain configured as in
[checkout setup](../../../docs/internals/development.md), build and run the
production release:

```sh
../../../bin/facet build
./build/server 3000
```

In another terminal run:

```sh
ruby verify.rb http://127.0.0.1:3000 prod
```

The check uses Safari WebDriver by default; enable Allow Remote Automation in
Safari. For Chrome, put matching ChromeDriver on PATH and run the same command
with `FACET_BROWSER=chrome`. See the
[component test documentation](../../../docs/guide/testing-and-deploy.md#component-tests)
for driver overrides.

To verify the development warning path, run the development server with the
pinned toolchain and WASI SDK configured (`SPINEL_DIR` and `WASI_SDK` as in the
checkout setup):

```sh
../../../bin/facet dev 3100
```

Then run the verifier against it with the `dev` mode argument:

```sh
ruby verify.rb http://127.0.0.1:3100 dev
```

The page captures `console.warn`, `console.log`, and `console.error` before
`/assets/facet.js` loads. In development, the duplicate-key warning is routed
to `console.warn`; the production build renders the same duplicate keyed
siblings without warning.
