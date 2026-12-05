import assert from "node:assert/strict";
import test from "node:test";
import { mkdtemp, readFile, writeFile, cp, rm, mkdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

// Run the actual runtime with a small DOM/Wasm host. FormData is a host double;
// the browser fixture checks native serialization separately.
test("enhanced submissions snapshot once and deliver to their original mounted instance", async () => {
  const dir = await mkdtemp(join(tmpdir(), "facet-runtime-test-"));
  const browser = resolve("framework/browser");
  try {
    for (const file of ["component_request.mjs", "javascript_adapters.mjs", "native_event.mjs", "focus_ref.mjs"]) {
      await cp(join(browser, file), join(dir, file));
    }
    const runtime = await readFile(process.env.FACET_TEST_RUNTIME || join(browser, "runtime.js"), "utf8");
    await writeFile(join(dir, "runtime.js"), runtime);
    await writeFile(join(dir, "package.json"), '{"type":"module"}');
    await mkdir(join(dir, "wasi"));
    await writeFile(join(dir, "wasi/index.js"), 'export class File {}\nexport class OpenFile {}\nexport class WASI { initialize() {} }\nexport const ConsoleStdout = {lineBuffered() {}};');
    await writeFile(join(dir, "morphdom.js"), 'export default function() {}');

    let observer;
    globalThis.MutationObserver = class { constructor(callback) { observer = callback; } observe() {} };
    class Element {
      constructor(attrs = {}) { this.attrs = attrs; this.isConnected = true; this.parentElement = null; }
      getAttribute(name) { return this.attrs[name] ?? null; }
      matches(selector) { return selector === "[data-ruby-component]" && !!this.dataset?.rubyComponent; }
      closest(selector) {
        if (selector === "[data-ruby-adapter]") return null;
        return this.matches(selector) ? this : this.parentElement?.closest(selector) ?? null;
      }
      querySelectorAll() { return []; }
    }
    class Form extends Element { constructor(attrs, fields) { super(attrs); this.fields = fields; } }
    globalThis.Element = Element;
    globalThis.HTMLFormElement = Form;
    globalThis.FormData = class extends URLSearchParams {
      constructor(form, submitter) { super(form.fields); if (submitter?.name) this.append(submitter.name, submitter.value); }
    };
    const root = new Element();
    root.dataset = { rubyComponent: "example", rubyProps: "{}", rubyEvents: "submit" };
    root.addEventListener = (type, listener) => { if (type === "submit") root.submit = listener; };
    root.ownerDocument = { location: new URL("https://example.test/") };
    globalThis.location = new URL("https://example.test/");
    globalThis.document = { documentElement: root, baseURI: location.href, querySelector: () => null };
    const calls = [];
    const requests = [];
    let startAction = () => {};
    const memory = new WebAssembly.Memory({ initial: 1 });
    const encoder = new TextEncoder();
    const decoder = new TextDecoder();
    let length = 0;
    function output(value) { const bytes = encoder.encode(value); new Uint8Array(memory.buffer, 8192, bytes.length).set(bytes); length = bytes.length; return 8192; }
    const ruby = {
      memory, init() {}, input_capacity: () => 4096, input_buffer: () => 0, output_length: () => length,
      mount: () => 1, value: () => output("<div></div>"), focus: () => output(""), request: () => output(""),
      update(_handle, inputLength) {
        const payload = JSON.parse(decoder.decode(new Uint8Array(memory.buffer, 0, inputLength)));
        calls.push(payload);
        if (payload.handler === "saving") startAction();
        return output(JSON.stringify({ markup: "<div></div>" }));
      },
      unmount() { calls.push({ handler: "unmounted" }); },
    };
    WebAssembly.instantiateStreaming = async () => ({ instance: { exports: ruby } });
    globalThis.fetch = (url, options) => {
      if (!options) return Promise.resolve({});
      return new Promise(resolveResponse => requests.push({ url: String(url), options, resolveResponse }));
    };
    const { componentsReady } = await import(pathToFileURL(join(dir, "runtime.js")));
    await componentsReady(root);
    function form(start = true) {
      const node = new Form({ method: "post", action: "/original", "data-ruby-on-response": "submitted", ...(start ? { "data-ruby-on-request-start": "saving" } : {}) }, { title: "before" });
      node.parentElement = root;
      return node;
    }
    function submit(node, submitter) {
      const event = { type: "submit", target: node, submitter, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, composedPath: () => [node, root] };
      root.submit(event);
      return event;
    }
    const first = form();
    const button = new Element({ formaction: "/override", formmethod: "post" });
    button.name = "intent"; button.value = "publish";
    let duplicate;
    startAction = () => {
      first.fields.title = "after";
      first.attrs.method = "get";
      duplicate = submit(first, new Element({ formmethod: "get" }));
    };
    assert.equal(submit(first, button).defaultPrevented, true);
    assert.ok(duplicate, "request-start hook runs before the request");
    assert.equal(duplicate.defaultPrevented, true);
    assert.equal(requests.length, 1);
    assert.equal(requests[0].url, "https://example.test/override");
    assert.equal(requests[0].options.body.toString(), "title=before&intent=publish");
    assert.equal(calls.filter(call => call.handler === "saving").length, 1);
    first.isConnected = false;
    first.parentElement = null;
    requests[0].resolveResponse({ status: 422, headers: new Headers({ "Content-Type": "application/json" }), json: async () => ({ error: "invalid" }) });
    await new Promise(resolve => setTimeout(resolve, 0));
    assert.deepEqual(calls.filter(call => call.handler === "submitted").map(call => [call.status, call.body]), [[422, { error: "invalid" }]]);

    const second = form(false);
    submit(second);
    second.isConnected = false;
    second.parentElement = null;
    requests[1].resolveResponse({ status: 201, headers: new Headers({ "Content-Type": "application/json" }), json: async () => ({ id: 7 }) });
    await new Promise(resolve => setTimeout(resolve, 0));
    assert.deepEqual(calls.filter(call => call.handler === "submitted").map(call => call.status), [422, 201]);

    const third = form(false);
    submit(third);
    root.isConnected = false;
    observer([{ target: root, removedNodes: [root], addedNodes: [] }]);
    requests[2].resolveResponse({ status: 200, headers: new Headers({ "Content-Type": "application/json" }), json: async () => ({}) });
    await new Promise(resolve => setTimeout(resolve, 0));
    assert.deepEqual(calls.filter(call => call.handler === "submitted").map(call => call.status), [422, 201]);
    assert.equal(calls.at(-1).handler, "unmounted");
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
