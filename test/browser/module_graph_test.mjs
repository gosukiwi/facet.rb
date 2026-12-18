import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const browserDirectory = fileURLToPath(new URL("../../framework/browser/", import.meta.url));

function browserModules() {
  return readdirSync(browserDirectory)
    .filter(name => name.endsWith(".mjs") || name === "runtime.js")
    .sort();
}

function exportsOf(source) {
  const names = new Set();
  for (const match of source.matchAll(/export\s+(?:async\s+)?(?:function|class|const|let|var)\s+([A-Za-z_$][\w$]*)/g)) {
    names.add(match[1]);
  }
  for (const match of source.matchAll(/export\s*\{([^}]*)\}/g)) {
    for (const entry of match[1].split(",")) {
      const part = entry.trim();
      if (!part) continue;
      const alias = part.split(/\s+as\s+/).at(-1).trim();
      names.add(alias);
    }
  }
  return names;
}

function importsOf(source) {
  const imports = [];
  for (const match of source.matchAll(/import\s+([\s\S]*?)\s+from\s+["']([^"']+)["']/g)) {
    const clause = match[1];
    const specifier = match[2];
    const braces = clause.match(/\{([\s\S]*?)\}/);
    const names = braces
      ? braces[1].split(",")
        .map(entry => entry.trim())
        .filter(Boolean)
        .map(entry => entry.split(/\s+as\s+/)[0].trim())
      : [];
    imports.push({ specifier, names });
  }
  for (const match of source.matchAll(/import\s+["']([^"']+)["']/g)) {
    imports.push({ specifier: match[1], names: [] });
  }
  return imports;
}

test("local browser module imports resolve to exported names", () => {
  const failures = [];
  const modules = browserModules();
  assert.ok(modules.includes("runtime.js"), "runtime.js should be part of the browser module graph");
  assert.ok(modules.includes("ownership.mjs"), "ownership.mjs should be part of the browser module graph");

  for (const name of modules) {
    const file = join(browserDirectory, name);
    const source = readFileSync(file, "utf8");
    for (const { specifier, names } of importsOf(source)) {
      if (!specifier.startsWith(".")) continue;
      const target = resolve(dirname(file), specifier);
      let targetSource;
      try {
        targetSource = readFileSync(target, "utf8");
      } catch {
        // The WASI shim is vendored during build from node_modules.
        if (!specifier.startsWith("./wasi/")) {
          failures.push(`${name}: relative import ${specifier} does not exist`);
        }
        continue;
      }
      const exports = exportsOf(targetSource);
      for (const imported of names) {
        if (!exports.has(imported)) {
          failures.push(`${name}: imports ${imported} from ${specifier}, but ${specifier} does not export it`);
        }
      }
    }
  }

  assert.deepEqual(failures, []);
});
