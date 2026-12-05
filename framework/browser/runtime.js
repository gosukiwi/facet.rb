import { componentRequest, jsonResponse } from "./component_request.mjs";
import { adapterSelector, insideAdapter, javascriptAdapters } from "./javascript_adapters.mjs";
import { dispatchNativeEvent, effectQueue, scheduleTurn } from "./native_event.mjs";
import { commitWithFocus } from "./focus_ref.mjs";
import { ConsoleStdout, File, OpenFile, WASI } from "./wasi/index.js";

const components = new Map();
const mounted = new WeakMap();
const pendingForms = new WeakMap();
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

function ownsNativeElement(root, element) {
  return element.closest(componentSelector) === root && !element.closest(adapterSelector);
}

function bindingFor(root, event) {
  const attribute = eventPrefix + event.type;
  for (const node of event.composedPath()) {
    if (node instanceof Element && ownsNativeElement(root, node)) {
      const handler = node.getAttribute(attribute);
      if (handler) return handler;
    }
    if (node === root) break;
  }
}

function formSubmission(root, event) {
  const form = event.target;
  if (!(form instanceof HTMLFormElement) || !ownsNativeElement(root, form)) return;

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

  return { form, handler, start: form.getAttribute("data-ruby-form-request-start"), url, body: new URLSearchParams(data) };
}

function mountEvents(root, signal) {
  let previous;
  let connection;
  const prepareRequest = componentRequest(root, signal, deliver);
  const adapters = javascriptAdapters(root, componentSelector, signal, dispatchPayload);
  const enqueue = effectQueue(() => !signal.aborted && root.isConnected);

  function drainCommands() {
    const { ruby, handle } = connection;
    return readOutput(ruby, ruby.request(handle));
  }

  function prepareCommands(commands) {
    return commands ? JSON.parse(commands).map(prepareRequest).filter(Boolean) : [];
  }

  function launchCommands(commands) {
    for (const launch of commands) launch().catch(console.error);
  }

  function runRequestedCommands() {
    launchCommands(prepareCommands(drainCommands()));
  }

  function turn(payload, event = null) {
    const { ruby, handle, morphdom } = connection;
    scheduleTurn({
      update: () => {
        const result = JSON.parse(readOutput(ruby, ruby.update(handle, writeInput(ruby, payload))));
        if (result.location) result.destination = new URL(result.location, location.href);
        return result;
      },
      event,
      takeFocus: () => readOutput(ruby, ruby.focus(handle)),
      drainCommands,
      enqueue,
      apply: (result, focus, commands) => {
        commitWithFocus(root, signal, () => focus, () => patch(result.markup, morphdom));
        launchCommands(commands);
        if (result.destination && result.destination.origin === location.origin) location.assign(result.destination);
      },
      prepare: prepareCommands,
    });
  }

  function deliver(handler, status, body) {
    if (signal.aborted || !root.isConnected) return;
    const { ruby } = connection;
    let payload = JSON.stringify({ kind: "response", handler, status, body });
    if (encoder.encode(payload).length > ruby.input_capacity()) {
      payload = JSON.stringify({ kind: "response", handler, status: 0, body: null });
    }
    turn(payload);
  }

  function commit(markup, ruby, handle, morphdom) {
    commitWithFocus(root, signal, () => readOutput(ruby, ruby.focus(handle)), () => patch(markup, morphdom));
  }

  function patch(markup, morphdom) {
    if (markup === previous) return;
    const ownershipChanges = [];
    morphdom(root, markup, {
      getNodeKey(node) {
        const key = node.getAttribute?.("id") || node.id;
        if (key && !insideAdapter(node)) return key;
      },
      onBeforeElUpdated(current, next) {
        adapters.prepare(current, next);
        if (current.matches(adapterSelector) !== next.matches(adapterSelector)) ownershipChanges.push(current);
        if (current !== root && (current.matches(componentSelector) || next.matches(componentSelector))) {
          if (current.dataset.rubyComponent === next.dataset.rubyComponent &&
              current.dataset.rubyProps === next.dataset.rubyProps) return false;
          detach(current);
          queueMicrotask(() => discover(current));
          return true;
        }
        return !current.isEqualNode(next);
      },
      onBeforeElChildrenUpdated(current, next) {
        return !adapters.preservesChildren(current, next);
      },
      onNodeDiscarded(node) {
        adapters.remove(node);
      },
    });
    previous = markup;
    ownershipChanges.forEach(discover);
    adapters.sync();
  }

  function dispatchPayload(payload) {
    turn(payload);
  }

  function dispatch(event) {
    if (event.type === "submit" && event.target instanceof HTMLFormElement &&
        ownsNativeElement(root, event.target) && pendingForms.has(event.target)) {
      event.preventDefault();
      return;
    }
    if (event.type === "submit" && connection && !event.defaultPrevented) {
      const submission = formSubmission(root, event);
      if (submission) {
        event.preventDefault();
        submit(submission).catch(console.error);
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

    try {
      dispatchNativeEvent(event, !!connection, nativeEvent => {
        if (signal.aborted || !root.isConnected) return;
        turn(payload, nativeEvent);
      }, ready);
    } catch (error) {
      console.error(error);
    }
  }

  async function submit({ form, handler, start, url, body }) {
    const reservation = {};
    const preventRepeat = event => { if (event.target === form) event.preventDefault(); };
    EventTarget.prototype.addEventListener.call(form, "submit", preventRepeat, { capture: true });
    pendingForms.set(form, reservation);
    const release = () => {
      EventTarget.prototype.removeEventListener.call(form, "submit", preventRepeat, { capture: true });
      if (pendingForms.get(form) === reservation) pendingForms.delete(form);
    };
    signal.addEventListener("abort", release, { once: true });
    try {
      if (start) turn(JSON.stringify({ handler: start, type: "request-start" }));
      const [status, responseBody] = await jsonResponse(
        () => ({ url, options: { method: "POST", body } }), signal,
      );

      if (signal.aborted || !root.isConnected) return;
      deliver(handler, status, responseBody);
    } finally {
      signal.removeEventListener("abort", release);
      release();
    }
  }

  const ready = Promise.all([componentFor(root), import("./morphdom.js")]).then(([ruby, library]) => {
    if (signal.aborted || !root.isConnected) return;
    const handle = ruby.mount(writeInput(ruby, root.dataset.rubyProps));
    try {
      commit(readOutput(ruby, ruby.value(handle)), ruby, handle, library.default);
      connection = { ruby, handle, morphdom: library.default };
      runRequestedCommands();
    } catch (error) {
      connection = undefined;
      ruby.unmount(handle);
      throw error;
    }
    return connection;
  });
  ready.catch(console.error);
  for (const type of root.dataset.rubyEvents.split(" ").filter(Boolean)) {
    root.addEventListener(type, dispatch, { capture: type !== "submit", passive: false, signal });
  }

  return {
    ready,
    sweepAdapters: adapters.sweep,
    release() {
      if (connection) connection.ruby.unmount(connection.handle);
    },
  };
}

function mount(root) {
  if (mounted.has(root) || !root.isConnected) return;
  const controller = new AbortController();
  const { ready, sweepAdapters, release } = mountEvents(root, controller.signal);
  mounted.set(root, {
    ready,
    sweepAdapters,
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

function componentRoots(node) {
  if (!(node instanceof Element)) return [];
  const descendants = [...node.querySelectorAll(componentSelector)];
  return node.matches(componentSelector) ? [node, ...descendants] : descendants;
}

export async function componentsReady(container) {
  // Let the observer discover any component roots added with this container.
  await Promise.resolve();
  const roots = componentRoots(container).filter(root => !insideAdapter(root));
  await Promise.all(roots.map(root => {
    const state = mounted.get(root);
    if (!state) throw new Error("No browser component was discovered at this element");
    return state.ready;
  }));
}

function discover(node) {
  for (const root of componentRoots(node)) {
    if (insideAdapter(root)) detach(root);
    else mount(root);
  }
}

discover(document.documentElement);
new MutationObserver((mutations) => {
  for (const mutation of mutations) {
    if (mutation.removedNodes.length) {
      const owner = mutation.target.closest(componentSelector);
      mounted.get(owner)?.sweepAdapters();
    }
    for (const node of mutation.removedNodes) {
      for (const root of componentRoots(node)) {
        if (!root.isConnected) detach(root);
      }
    }
    for (const node of mutation.addedNodes) discover(node);
  }
}).observe(document.documentElement, { childList: true, subtree: true });
