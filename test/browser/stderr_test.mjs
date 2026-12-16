import assert from "node:assert/strict";
import { test } from "node:test";
import { routeStderr } from "../../framework/browser/stderr.mjs";

test("stderr routes framework warnings to console.warn and other lines to console.error", t => {
  const warnings = [];
  const errors = [];
  t.mock.method(console, "warn", line => warnings.push(line));
  t.mock.method(console, "error", line => errors.push(line));

  routeStderr('Facet warning: duplicate sibling keys: "dup"');
  routeStderr("ordinary client stderr");

  assert.deepEqual(warnings, ['Facet warning: duplicate sibling keys: "dup"']);
  assert.deepEqual(errors, ["ordinary client stderr"]);
});
