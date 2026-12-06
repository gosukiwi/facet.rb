export const adapterSelector = "[data-ruby-adapter]";
const nameAttribute = "data-ruby-adapter";
const optionsAttribute = "data-ruby-adapter-options";
const bindingPrefix = "data-ruby-adapter-on-";

export function insideAdapter(node) {
  return !!node.parentElement?.closest(adapterSelector);
}

export function javascriptAdapters(root, componentSelector, signal, dispatch,
                                   load = (name) => import(new URL(`./adapters/${name}.js`, import.meta.url))) {
  const active = new Map();

  function owned(container) {
    return container.isConnected && container.closest(componentSelector) === root &&
      !insideAdapter(container);
  }

  function current(container, state) {
    return active.get(container) === state && owned(container) &&
      container.getAttribute(nameAttribute) === state.name;
  }

  function remove(container) {
    const state = active.get(container);
    if (!state) return;
    active.delete(container);
    try {
      state.instance?.destroy();
    } catch (error) {
      console.error(error);
    }
  }

  function sweep() {
    for (const [container, state] of active) {
      if (!current(container, state)) remove(container);
    }
  }

  function update(container, state) {
    const options = container.getAttribute(optionsAttribute) ?? "{}";
    if (state.options === options) return;
    state.options = options;
    state.instance.update(JSON.parse(options));
  }

  function start(container, name) {
    const state = { name };
    active.set(container, state);

    function emit(type, detail) {
      if (typeof type !== "string" || !/^[a-z][a-z0-9-]*$/.test(type) || !current(container, state)) return;
      const binding = bindingPrefix + type;
      const handler = container.getAttribute(binding);
      if (!handler) return;
      try {
        const payload = JSON.stringify({ handler, type, detail: detail ?? null });
        queueMicrotask(() => {
          if (current(container, state) && container.getAttribute(binding) === handler) {
            try {
              dispatch(payload);
            } catch (error) {
              console.error(error);
            }
          }
        });
      } catch (error) {
        console.error(error);
      }
    }

    load(name).then((module) => {
      if (!current(container, state)) return;
      state.options = container.getAttribute(optionsAttribute) ?? "{}";
      state.instance = module.mount(container, JSON.parse(state.options), emit);
    }).catch((error) => {
      if (current(container, state)) console.error(error);
    });
  }

  function sync() {
    if (signal.aborted) return;
    sweep();
    const containers = [...root.querySelectorAll(adapterSelector)];
    if (root.matches(adapterSelector)) containers.unshift(root);
    for (const container of containers) {
      if (!owned(container)) continue;
      const state = active.get(container);
      try {
        if (state?.instance) {
          update(container, state);
        } else if (!state) {
          const name = container.getAttribute(nameAttribute);
          if (name && /^[a-z][a-z0-9_]*$/.test(name)) start(container, name);
        }
      } catch (error) {
        console.error(error);
      }
    }
  }

  signal.addEventListener("abort", () => {
    for (const container of active.keys()) remove(container);
  }, { once: true });

  return {
    sync,
    sweep,
    remove,
    prepare(container, next) {
      const state = active.get(container);
      if (state && state.name !== next.getAttribute(nameAttribute)) remove(container);
    },
    preservesChildren(current, next) {
      const state = active.get(current);
      return !!state && state.name === next.getAttribute(nameAttribute);
    },
  };
}
