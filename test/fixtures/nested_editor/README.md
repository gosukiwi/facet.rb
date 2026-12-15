# Nested editor browser regression

From this directory, with the pinned Spinel and WASI toolchain configured as in
[checkout setup](../../../docs/internals/development.md), run:

```sh
../../../bin/facet build
./build/server 3000
```

In another terminal run `ruby verify.rb http://127.0.0.1:3000`. The check uses
Safari WebDriver by default; enable Allow Remote Automation in Safari. For Chrome,
put matching ChromeDriver on PATH and run:

```sh
FACET_BROWSER=chrome ruby verify.rb http://127.0.0.1:3000
```

See the [component test documentation](../../../docs/guide/testing-and-deploy.md#component-tests) for
driver overrides. The check types into the nested editor, checks the parent
re-render preserves its state and selection, then checks changed props create a
fresh child. Before advancing, it clicks **Toggle details** twice to hide and
restore the paired server content and verifies that the editor keeps its value
and mount. The restored paragraph stays bold and shows the literal text
`Server <em>details</em> & notes`.

The check also opens `/?large=1` and verifies that the parent mounts with a
paired server paragraph containing over 64 KiB of UTF-8 text intact.

Open `/?nested=1` to check server-created paired client panels. **Re-render
twin** in the left panel increments its count independently of the right
panel. **Re-render visible** and **Re-render tree** leave both counts intact.
**Toggle hidden** reveals a third twin with the same escaped Unicode text.
Its count starts at zero each time it is revealed and its re-render button
works after every mount. The **other** tree keeps its own content.
