import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("copy confirmations belong to the preview that was copied", async (t) => {
  const writes = [];
  const navigatorDescriptor = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", {
    configurable: true,
    value: { clipboard: { writeText: (text) => new Promise((resolve) => writes.push({ text, resolve })) } },
  });
  globalThis.document = {
    createElement() {
      return {
        addEventListener(_name, listener) { this.click = listener; },
        get innerText() { return this.innerHTML; },
      };
    },
  };
  t.after(() => {
    delete globalThis.document;
    delete globalThis.navigator;
    if (navigatorDescriptor) Object.defineProperty(globalThis, "navigator", navigatorDescriptor);
  });

  const script = await readFile(new URL("../../examples/posts/assets/adapters/markdown_preview.js", import.meta.url), "utf8");
  const markdown = "data:text/javascript," + encodeURIComponent("export default () => ({ render: (source) => source })");
  const moduleSource = script.replace('import("markdown-it")', 'import("' + markdown + '")');
  const { mount } = await import("data:text/javascript," + encodeURIComponent(moduleSource));
  const container = {
    replaceChildren(...children) { this.children = children; },
  };
  const events = [];
  const preview = mount(container, { source: "first draft" }, (...args) => events.push(args));
  const copy = container.children[1];

  const first = copy.click();
  preview.update({ source: "new draft" });
  writes[0].resolve();
  await first;
  assert.deepEqual(events, []);

  const second = copy.click();
  writes[1].resolve();
  await second;
  assert.deepEqual(events, [["copied", { copied: true }]]);

  const third = copy.click();
  preview.destroy();
  writes[2].resolve();
  await third;
  assert.deepEqual(events, [["copied", { copied: true }]]);
  assert.deepEqual(writes.map(({ text }) => text), ["first draft", "new draft", "new draft"]);
});
