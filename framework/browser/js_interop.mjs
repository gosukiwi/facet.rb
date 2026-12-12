import { insideAdapter } from "./javascript_adapters.mjs";

class InteropSoftError extends Error {}

export function jsInterop(root, componentSelector, signal, deliverJs, { importModule } = {}) {
  const loadModule = importModule ?? ((specifier) =>
    import(specifier.startsWith(".") || specifier.startsWith("/") ? new URL(specifier, root.baseURI).href : specifier)
  );

  const handles = new Map();
  const callbacks = new Map();
  let nextCallbackHandle = -1;
  let queue = Promise.resolve();

  signal.addEventListener("abort", () => {
    handles.clear();
    callbacks.clear();
  }, { once: true });

  function active() {
    return !signal.aborted && root.isConnected;
  }

  function resolveRef(name) {
    const candidates = [root, ...root.querySelectorAll("[data-ruby-ref]")].filter(
      (node) => node.getAttribute("data-ruby-ref") === name &&
        node.closest(componentSelector) === root &&
        !insideAdapter(node)
    );
    if (candidates.length !== 1) {
      throw new InteropSoftError(`Missing or ambiguous ref: ${name}`);
    }
    return candidates[0];
  }

  function resolveHandle(id) {
    if (!handles.has(id)) {
      throw new InteropSoftError(`Disposed or unknown JS handle: ${id}`);
    }
    return handles.get(id);
  }

  function resolveGlobal(path) {
    const parts = path.split(".");
    let parent = globalThis;
    let value = globalThis;
    for (const part of parts) {
      if (value == null) {
        throw new Error(`Undefined global: ${path}`);
      }
      parent = value;
      value = parent[part];
    }
    if (value === undefined) {
      throw new Error(`Undefined global: ${path}`);
    }
    return { value, parent };
  }

  function resolveCallback(handler) {
    let fn = callbacks.get(handler);
    if (fn) return fn;

    fn = (...fnArgs) => {
      if (!active()) return;
      const first = fnArgs[0];
      if (first !== null && (typeof first === "object" || typeof first === "function")) {
        const id = nextCallbackHandle--;
        handles.set(id, first);
        deliverJs(handler, { __facet_js_ref: id });
      } else {
        deliverJs(handler, first === undefined ? null : first);
      }
    };
    callbacks.set(handler, fn);
    return fn;
  }

  function resolveArg(value) {
    if (value === null || typeof value !== "object") return value;
    if (Array.isArray(value)) return value.map(resolveArg);
    if (Object.hasOwn(value, "__facet_ref")) return resolveRef(value.__facet_ref);
    if (Object.hasOwn(value, "__facet_js_ref")) return resolveHandle(value.__facet_js_ref);
    if (Object.hasOwn(value, "__facet_js_cb")) return resolveCallback(value.__facet_js_cb);

    const resolved = {};
    for (const [key, item] of Object.entries(value)) {
      resolved[key] = resolveArg(item);
    }
    return resolved;
  }

  function resolveArgs(args = []) {
    return args.map(resolveArg);
  }

  async function executeCommand(cmd) {
    switch (cmd.op) {
      case "call": {
        const { value: fn, parent } = resolveGlobal(cmd.path);
        return await fn.apply(parent, resolveArgs(cmd.args));
      }
      case "import":
        return await loadModule(cmd.path);
      case "new": {
        const { value: Ctor } = resolveGlobal(cmd.path);
        return new Ctor(...resolveArgs(cmd.args));
      }
      case "call_object": {
        const target = resolveHandle(cmd.target);
        return await target[cmd.method](...resolveArgs(cmd.args));
      }
      case "new_object": {
        const target = resolveHandle(cmd.target);
        return new target[cmd.method](...resolveArgs(cmd.args));
      }
      case "get_object": {
        const target = resolveHandle(cmd.target);
        return target[cmd.prop];
      }
      case "set_object": {
        const target = resolveHandle(cmd.target);
        target[cmd.prop] = resolveArg(cmd.value);
        return undefined;
      }
      case "call_ref": {
        const el = resolveRef(cmd.ref);
        return await el[cmd.method](...resolveArgs(cmd.args));
      }
      case "get_ref": {
        const el = resolveRef(cmd.ref);
        return el[cmd.prop];
      }
      case "set_ref": {
        const el = resolveRef(cmd.ref);
        el[cmd.prop] = resolveArg(cmd.value);
        return undefined;
      }
      case "dispose":
        handles.delete(cmd.target);
        return undefined;
      default:
        throw new Error(`Unknown JS interop op: ${cmd.op}`);
    }
  }

  async function executeBatch(commands) {
    for (const cmd of commands) {
      if (!active()) return;
      try {
        const result = await executeCommand(cmd);
        if (!active()) return;
        if (cmd.id != null) handles.set(cmd.id, result);
        if (cmd.on_result) deliverJs(cmd.on_result, result === undefined ? null : result);
      } catch (error) {
        if (!active()) return;
        if (cmd.on_error) {
          deliverJs(cmd.on_error, error?.message ?? String(error));
        } else if (error instanceof InteropSoftError) {
          console.warn(error);
        } else {
          console.error(error);
        }
      }
    }
  }

  function run(commands) {
    if (!commands?.length || !active()) return queue;
    const next = queue.then(() => executeBatch(commands));
    queue = next.catch(() => {});
    return next;
  }

  return { run };
}
