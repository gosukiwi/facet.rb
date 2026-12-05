import { componentRequest, componentTurn } from "./component_request.mjs";
import { ConsoleStdout, File, OpenFile, WASI } from "./wasi/index.js";

const components = new Map();
const mounted = new WeakMap();
const encoder = new TextEncoder();
const decoder = new TextDecoder();
const componentSelector = "[data-ruby-component]";
const eventPrefix = "data-ruby-on-";

async function loadComponent(name) {
  const wasi = new WASI([], ["SPINEL_GC_SLAB=0"], [
    new OpenFile(new File([])),
    ConsoleStdout.lineBuffered((line) => console.log(line)),
    ConsoleStdout.lineBuffered((line) => console.error(line)),
  ]);
  const { instance } = await WebAssembly.instantiateStreaming(
    fetch(`/assets/client/${encodeURIComponent(name)}.wasm`),
    { wasi_snapshot_preview1: wasi.wasiImport },
  );

  wasi.initialize(instance);
  instance.exports.init();
  return instance.exports;
}

function componentFor(root) {
  const name = root.dataset.rubyComponent;
  if (!components.has(name)) components.set(name, loadComponent(name));
  return components.get(name);
}

function writeInput(ruby, value) {
  const bytes = encoder.encode(value);
  if (bytes.length > ruby.input_capacity()) throw new RangeError("Component input is too long.");
  new Uint8Array(ruby.memory.buffer, ruby.input_buffer(), bytes.length).set(bytes);
  return bytes.length;
}

function readOutput(ruby, pointer) {
  return decoder.decode(new Uint8Array(ruby.memory.buffer, pointer, ruby.output_length()));
}

function bindingFor(root, event) {
  const attribute = eventPrefix + event.type;
  for (const node of event.composedPath()) {
    if (node instanceof Element && node.closest(componentSelector) === root) {
      const handler = node.getAttribute(attribute);
      if (handler) return handler;
    }
    if (node === root) break;
  }
}

function formSubmission(root, event) {
  const form = event.target;
  if (!(form instanceof HTMLFormElement) || form.closest(componentSelector) !== root) return;

  const handler = form.getAttribute("data-ruby-on-response");
  if (!handler) return;
  const submitter = event.submitter;
  const action = submitter?.getAttribute("formaction") ?? form.getAttribute("action");
  const url = new URL(action || location.href, document.baseURI);
  const method = submitter?.getAttribute("formmethod") ?? form.getAttribute("method");
  const enctype = submitter?.getAttribute("formenctype") ?? form.getAttribute("enctype");
  const target = submitter?.getAttribute("formtarget") ?? form.getAttribute("target") ?? document.querySelector("base[target]")?.target;
  if (url.origin !== location.origin || method?.toLowerCase() !== "post" ||
      (enctype && enctype.toLowerCase() !== "application/x-www-form-urlencoded") ||
      (target && target.toLowerCase() !== "_self")) return;

  const data = new FormData(form, submitter);
  for (const value of data.values()) if (typeof value !== "string") return;

  return { form, handler, url, body: new URLSearchParams(data) };
}

function mountEvents(root, signal) {
  let previous;
  let connection;
  const pendingForms = new WeakSet();
  const dispatchRequest = componentRequest(root, signal, deliver);

  function drainCommands() {
    const { ruby, handle } = connection;
    return readOutput(ruby, ruby.request(handle));
  }

  function dispatchCommands(command) {
    for (const request of JSON.parse(command)) dispatchRequest(request).catch(console.error);
  }

  function runRequestedCommands() {
    const command = drainCommands();
    if (command) dispatchCommands(command);
  }

  function deliver(handler, status, body) {
    const { ruby, handle, morphdom } = connection;
    let payload = JSON.stringify({ type: "response", handler, status, body });
    if (encoder.encode(payload).length > ruby.input_capacity()) {
      payload = JSON.stringify({ type: "response", handler, status: 0, body: null });
    }
    const result = componentTurn(() => {
      const pointer = ruby.update(handle, writeInput(ruby, payload));
      const result = JSON.parse(readOutput(ruby, pointer));
      patch(result.markup, morphdom);
      return result;
    }, drainCommands, dispatchCommands);
    if (result.location) {
      const destination = new URL(result.location, location.href);
      if (destination.origin === location.origin) location.assign(destination);
    }
  }

  function patch(markup, morphdom) {
    if (markup === previous) return;
    morphdom(root, markup, {
      onBeforeElUpdated(current, next) {
        if (current !== root && (current.matches(componentSelector) || next.matches(componentSelector))) {
          if (current.dataset.rubyComponent === next.dataset.rubyComponent &&
              current.dataset.rubyProps === next.dataset.rubyProps) return false;
          detach(current);
          queueMicrotask(() => discover(current));
          return true;
        }
        return !current.isEqualNode(next);
      },
    });
    previous = markup;
  }

  function dispatch(event) {
    if (event.type === "submit" && connection && !event.defaultPrevented) {
      const submission = formSubmission(root, event);
      if (submission) {
        event.preventDefault();
        if (!pendingForms.has(submission.form)) submit(submission).catch(console.error);
        return;
      }
    }

    const handler = bindingFor(root, event);
    if (!handler) return;

    const target = event.target;
    const payload = JSON.stringify({
      handler,
      type: event.type,
      value: target?.value ?? "",
      checked: target?.checked ?? false,
      key: event.key ?? "",
    });

    ready.then((state) => {
      if (!state || signal.aborted) return;
      const { ruby, handle, morphdom } = state;
      componentTurn(() => {
        const pointer = ruby.update(handle, writeInput(ruby, payload));
        patch(readOutput(ruby, pointer), morphdom);
      }, drainCommands, dispatchCommands);
    }).catch(console.error);
  }

  async function submit({ form, handler, url, body }) {
    pendingForms.add(form);
    try {
      let status = 0;
      let responseBody = null;
      try {
        const response = await fetch(url, {
          method: "POST", body, headers: { Accept: "application/json" }, redirect: "error", signal,
        });
        const type = response.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase();
        if (type === "application/json") {
          responseBody = await response.json();
          status = response.status;
        }
      } catch (error) {
        if (signal.aborted) return;
        console.error(error);
      }

      if (signal.aborted || !form.isConnected || form.closest(componentSelector) !== root) return;
      deliver(handler, status, responseBody);
    } finally {
      pendingForms.delete(form);
    }
  }

  const ready = Promise.all([componentFor(root), import("./morphdom.js")]).then(([ruby, library]) => {
    if (signal.aborted) return;
    const handle = ruby.mount(writeInput(ruby, root.dataset.rubyProps));
    try {
      patch(readOutput(ruby, ruby.value(handle)), library.default);
    } catch (error) {
      ruby.unmount(handle);
      throw error;
    }
    connection = { ruby, handle, morphdom: library.default };
    runRequestedCommands();
    return connection;
  });
  ready.catch(console.error);
  for (const type of root.dataset.rubyEvents.split(" ").filter(Boolean)) {
    root.addEventListener(type, dispatch, { capture: type !== "submit", signal });
  }

  return {
    ready,
    release() {
      if (connection) connection.ruby.unmount(connection.handle);
    },
  };
}

function mount(root) {
  if (mounted.has(root) || !root.isConnected) return;
  const controller = new AbortController();
  const { ready, release } = mountEvents(root, controller.signal);
  mounted.set(root, {
    ready,
    detach() {
      controller.abort();
      release();
    },
  });
}

function detach(root) {
  const state = mounted.get(root);
  if (!state) return;
  mounted.delete(root);
  state.detach();
}

export async function componentReady(root) {
  const state = mounted.get(root);
  if (!state) throw new Error("No browser component was discovered at this element");
  await state.ready;
}

function componentRoots(node) {
  if (!(node instanceof Element)) return [];
  const descendants = [...node.querySelectorAll(componentSelector)];
  return node.matches(componentSelector) ? [node, ...descendants] : descendants;
}

function discover(node) {
  componentRoots(node).forEach(mount);
}

discover(document.documentElement);
new MutationObserver((mutations) => {
  for (const mutation of mutations) {
    for (const node of mutation.removedNodes) {
      for (const root of componentRoots(node)) {
        if (!root.isConnected) detach(root);
      }
    }
    for (const node of mutation.addedNodes) discover(node);
  }
}).observe(document.documentElement, { childList: true, subtree: true });
