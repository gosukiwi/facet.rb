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

function mountEvents(root, signal) {
  let previous;
  let connection;

  function patch(markup, morphdom) {
    if (markup === previous) return;
    morphdom(root, markup, {
      onBeforeElUpdated(current, next) {
        if (current !== root && current.matches(componentSelector)) {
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
      const pointer = ruby.update(handle, writeInput(ruby, payload));
      patch(readOutput(ruby, pointer), morphdom);
    }).catch(console.error);
  }

  const ready = Promise.all([componentFor(root), import("./morphdom.js")]).then(([ruby, library]) => {
    if (signal.aborted) return;
    const handle = ruby.mount(writeInput(ruby, root.dataset.rubyProps));
    connection = { ruby, handle, morphdom: library.default };
    patch(readOutput(ruby, ruby.value(handle)), library.default);
    return connection;
  });
  ready.catch(console.error);
  for (const type of root.dataset.rubyEvents.split(" ")) {
    root.addEventListener(type, dispatch, { capture: true, signal });
  }

  return () => {
    if (connection) connection.ruby.unmount(connection.handle);
  };
}

function mountLegacy(root, signal) {
  const output = root.matches("output") ? root : root.querySelector("output");
  const inputId = output?.htmlFor.value;
  const input = inputId ? document.getElementById(inputId) : root.querySelector("input, textarea");
  if (!output || !input) return;

  let connection;
  componentFor(root).then((ruby) => {
    if (signal.aborted) return;
    const handle = ruby.mount(writeInput(ruby, input.value));
    connection = { ruby, handle };
    output.textContent = readOutput(ruby, ruby.value(handle));
    input.addEventListener("input", () => {
      try {
        output.textContent = readOutput(ruby, ruby.update(handle, writeInput(ruby, input.value)));
      } catch (error) {
        output.textContent = error.message;
      }
    }, { signal });
  }).catch((error) => {
    output.textContent = "Live output unavailable.";
    console.error(error);
  });

  return () => {
    if (connection) connection.ruby.unmount(connection.handle);
  };
}

function mount(root) {
  if (mounted.has(root) || !root.isConnected) return;
  const controller = new AbortController();
  const release = root.hasAttribute("data-ruby-props")
    ? mountEvents(root, controller.signal)
    : mountLegacy(root, controller.signal);
  mounted.set(root, () => {
    controller.abort();
    release?.();
  });
}

function detach(root) {
  const release = mounted.get(root);
  if (!release) return;
  mounted.delete(root);
  release();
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
