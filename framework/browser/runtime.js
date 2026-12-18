import { enhancedForm } from "./enhanced_form.mjs";
import { componentRequest, commitRequests, launchCommands } from "./component_request.mjs";
import { adapterSelector, insideAdapter, javascriptAdapters } from "./javascript_adapters.mjs";
import { dispatchNativeEvent, effectQueue, scheduleTurn } from "./native_event.mjs";
import { commitWithFocus } from "./focus_ref.mjs";
import { jsInterop } from "./js_interop.mjs";
import { mountPayload, mountProps, mountScope, keepsMount, preserveMount } from "./client_tree.mjs";
import { createNodeKey } from "./dom_keys.mjs";
import { ownedBy, portalOwner } from "./ownership.mjs";
import { createPortalManager } from "./portal.mjs";
import { routeStderr } from "./stderr.mjs";
import { ConsoleStdout, File, OpenFile, WASI } from "./wasi/index.js";

const components = new Map();
const mounted = new WeakMap();
const portalManagers = new Set();
const encoder = new TextEncoder();
const decoder = new TextDecoder();
const componentSelector = "[data-ruby-component]";
const eventPrefix = "data-ruby-on-";

async function loadComponent(name) {
  const wasi = new WASI([], ["SPINEL_GC_SLAB=0"], [
    new OpenFile(new File([])),
    ConsoleStdout.lineBuffered((line) => console.log(line)),
    ConsoleStdout.lineBuffered(routeStderr),
  ]);
  const { instance } = await WebAssembly.instantiateStreaming(
    fetch(new URL(`./client/${encodeURIComponent(name)}.wasm`, import.meta.url)),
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

function mountInstance(ruby, props, scope) {
  const bytes = encoder.encode(mountPayload(props, scope));
  const buffer = ruby.allocate_mount_input(bytes.length);
  if (!buffer) throw new RangeError("Could not allocate component mount input.");
  try {
    // The allocation can grow Wasm memory, so obtain the buffer afterward.
    new Uint8Array(ruby.memory.buffer, buffer, bytes.length).set(bytes);
    return ruby.mount(buffer, bytes.length);
  } finally {
    ruby.release_mount_input(buffer);
  }
}

function readOutput(ruby, pointer) {
  return decoder.decode(new Uint8Array(ruby.memory.buffer, pointer, ruby.output_length()));
}

function ownsNativeElement(root, element) {
  return ownedBy(root, element, componentSelector) && !element.closest(adapterSelector);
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

function mountEvents(root, signal) {
  let previous;
  let connection;
  let activeMorphdom;
  const handledNativeEvents = new WeakSet();
  const attachedPortalTargets = new Set();
  const eventTypes = root.dataset.rubyEvents.split(" ").filter(Boolean);
  const prepareRequest = componentRequest(root, signal, deliver);
  const handleSubmit = enhancedForm({
    signal, owns: form => ownsNativeElement(root, form),
    start: handler => turn(JSON.stringify({ handler, type: "request-start" })), deliver,
  });
  const adapters = javascriptAdapters(root, componentSelector, signal, dispatchPayload);
  const interop = jsInterop(root, componentSelector, signal, deliverJs);
  const portals = createPortalManager({
    root,
    signal,
    document: root.ownerDocument ?? (typeof document === "undefined" ? undefined : document),
    hooks: {
      patchElement,
      detachSubtree,
      onPortalTargetMounted: attachPortalTarget,
      onPortalTargetUnmounted: detachPortalTarget,
    },
  });
  portalManagers.add(portals);
  signal.addEventListener("abort", () => portalManagers.delete(portals), { once: true });
  signal.addEventListener("abort", () => {
    for (const target of [...attachedPortalTargets]) detachPortalTarget(target);
  }, { once: true });
  const enqueue = effectQueue(() => !signal.aborted && root.isConnected);

  function drainCommands() {
    const { ruby, handle } = connection;
    return {
      request: readOutput(ruby, ruby.request(handle)),
      js: readOutput(ruby, ruby.js(handle)),
    };
  }

  function prepareCommands(commands) {
    return {
      request: commands.request ? JSON.parse(commands.request).map(prepareRequest).filter(Boolean) : [],
      js: commands.js ? JSON.parse(commands.js) : [],
    };
  }

  function runRequestedCommands() {
    const commands = prepareCommands(drainCommands());
    launchCommands(commands.request);
    interop.run(commands.js);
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
        commitRequests(() => commitWithFocus(root, signal, () => focus, () => patch(result.markup, morphdom)), commands.request);
        interop.run(commands.js);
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

  function deliverJs(handler, value) {
    if (signal.aborted || !root.isConnected) return;
    const { ruby } = connection;
    const payload = JSON.stringify({ kind: "js", handler, value: value === undefined ? null : value });
    if (encoder.encode(payload).length > ruby.input_capacity()) {
      console.error(`JS interop payload for ${handler} exceeds input capacity`);
      return;
    }
    turn(payload);
  }

  function commit(markup, ruby, handle, morphdom) {
    commitWithFocus(root, signal, () => readOutput(ruby, ruby.focus(handle)), () => patch(markup, morphdom));
  }

  function morphOptions(nodeKey, { detachDiscarded = false } = {}) {
    const ownershipChanges = [];
    return {
      options: {
        getNodeKey(node) {
          return nodeKey(node);
        },
        onBeforeElUpdated(current, next) {
          if (current === root) preserveMount(current, next);
          adapters.prepare(current, next);
          if (current.matches(adapterSelector) !== next.matches(adapterSelector)) ownershipChanges.push(current);
          if (current !== root && (current.matches(componentSelector) || next.matches(componentSelector))) {
            if (keepsMount(current, next)) return false;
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
          if (detachDiscarded) detachSubtree(node);
          else adapters.remove(node);
        },
      },
      finish() {
        ownershipChanges.forEach(discover);
      },
    };
  }

  function patchElement(oldElement, newElement) {
    if (typeof activeMorphdom !== "function") return newElement;
    const morph = morphOptions(createNodeKey(oldElement), { detachDiscarded: true });
    const result = activeMorphdom(oldElement, newElement, morph.options);
    morph.finish();
    return result;
  }

  function detachSubtree(node) {
    if (!node) return;
    adapters.remove(node);
    for (const child of componentRoots(node)) detach(child);
  }

  function isExternalPortalTarget(target) {
    if (!target || target === root) return false;
    if (typeof root.contains === "function" && root.contains(target)) return false;
    return typeof target.addEventListener === "function";
  }

  function attachPortalTarget(target) {
    if (!isExternalPortalTarget(target) || attachedPortalTargets.has(target)) return;
    for (const type of eventTypes) {
      target.addEventListener(type, dispatchPortalTarget, { capture: type !== "submit", passive: false });
    }
    attachedPortalTargets.add(target);
  }

  function detachPortalTarget(target) {
    if (!attachedPortalTargets.has(target)) return;
    for (const type of eventTypes) {
      target.removeEventListener(type, dispatchPortalTarget, { capture: type !== "submit" });
    }
    attachedPortalTargets.delete(target);
  }

  function patch(markup, morphdom) {
    activeMorphdom = morphdom;
    if (markup !== previous) {
      const morph = morphOptions(createNodeKey(root));
      const parked = [];
      for (const manager of portalManagers) {
        const token = manager.suspendTargets?.(target => target === root || root.contains?.(target));
        if (token?.length) parked.push([manager, token]);
      }
      try {
        morphdom(root, markup, morph.options);
        previous = markup;
        morph.finish();
      } finally {
        for (const [manager, token] of parked) manager.resumeTargets?.(token);
      }
    }
    portals.reconcile(morphdom);
    adapters.sync();
  }

  function dispatchPayload(payload) {
    turn(payload);
  }

  function portalContentTouched(event) {
    const path = typeof event.composedPath === "function" ? event.composedPath() : [];
    for (const node of path) {
      if (node && node.nodeType === 1 && portalOwner(node) === root) return true;
    }
    return false;
  }

  function dispatchPortalTarget(event) {
    if (handledNativeEvents.has(event)) return;
    if (!portalContentTouched(event)) return;
    dispatch(event);
  }

  function dispatch(event) {
    if (handledNativeEvents.has(event)) return;
    handledNativeEvents.add(event);
    const submission = handleSubmit(event, !!connection);
    if (submission !== undefined) {
      submission?.catch(console.error);
      return;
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

  const ready = Promise.all([componentFor(root), import("./morphdom.js")]).then(([ruby, library]) => {
    if (signal.aborted || !root.isConnected) return;
    const handle = mountInstance(ruby, mountProps(root), mountScope(root));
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
  for (const type of eventTypes) {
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
      for (const manager of portalManagers) manager.prune();
    }
    for (const node of mutation.removedNodes) {
      for (const root of componentRoots(node)) {
        if (!root.isConnected) detach(root);
      }
    }
    for (const node of mutation.addedNodes) discover(node);
  }
}).observe(document.documentElement, { childList: true, subtree: true });
