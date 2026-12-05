# Nested editor browser regression

From this directory, with the pinned Spinel and WASI toolchain configured as in
[the project README](../../../README.md), run:

```sh
../../../bin/facet build
./build/server 3000
```

In another terminal run `ruby verify.rb http://127.0.0.1:3000`. Safari must
have Allow Remote Automation enabled. The check uses Safari WebDriver by default;
`FACET_WEBDRIVER` and `FACET_WEBDRIVER_URL` select another driver or a running
driver, as described in the project README. It types into the nested editor,
checks the parent re-render preserves its state and selection, then checks a
change of props creates a fresh child.
