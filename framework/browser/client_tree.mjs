const scopes = new WeakMap();
let nextScope = 0;

export function mountPayload(props, scope) {
  return `{"props":${props},"scope":${JSON.stringify(scope ?? null)}}`;
}

function scopeFor(root) {
  const source = root.dataset.rubyTree;
  if (source === undefined) return;
  const current = scopes.get(root);
  if (current?.source === source) return current;
  const { children, records } = JSON.parse(source);
  const scope = { source, children, records, id: String(nextScope++) };
  scopes.set(root, scope);
  return scope;
}

function referenceFor(root) {
  const reference = root.dataset.rubyMount;
  if (reference === undefined) return;
  const separator = reference.indexOf(":");
  // SSR uses local indexes. Restored children name their scope even inside another tree.
  const id = separator === -1 ? undefined : reference.slice(0, separator);
  const index = reference.slice(separator + 1);
  for (let parent = root.parentElement; parent; parent = parent.parentElement) {
    const scope = scopeFor(parent);
    if (scope && (id === undefined || scope.id === id)) return { scope, index };
  }
  throw new Error(`Missing client tree for mount ${reference}`);
}

function renderTemplate(parts, scope) {
  let markup = "";
  for (const part of parts) {
    if (typeof part === "string") {
      markup += part;
    } else {
      const { opening, body } = scope.records[part];
      markup += `${opening} data-ruby-mount="${scope.id}:${part}"${renderTemplate(body, scope)}`;
    }
  }
  return markup;
}

export function mountProps(root) {
  const reference = referenceFor(root);
  const scope = reference?.scope ?? scopeFor(root);
  if (!scope) return root.dataset.rubyProps;

  const { props, children: template } = reference
    ? scope.records[reference.index]
    : { props: root.dataset.rubyProps, children: scope.children };
  if (!template) return props;
  const children = JSON.stringify([true, renderTemplate(template, scope)]);
  // The server emits a JSON object with a value field and reserves children for the fragment.
  return `${props.slice(0, -1)},"children":${children}}`;
}

export function mountScope(root) {
  const reference = referenceFor(root);
  if (reference) {
    const { scope } = reference.scope.records[reference.index];
    return scope ?? null;
  }
  return root.dataset.rubyScope ?? null;
}

export function keepsMount(current, next) {
  if (current.dataset.rubyComponent !== next.dataset.rubyComponent) return false;
  const reference = referenceFor(current);
  if (reference) return next.dataset.rubyMount === `${reference.scope.id}:${reference.index}`;
  return next.dataset.rubyMount === undefined && current.dataset.rubyProps === next.dataset.rubyProps &&
    current.dataset.rubyTree === next.dataset.rubyTree;
}

export function preserveMount(current, next) {
  // The rendered root only supplies markup. Its mount data stays on the existing element.
  for (const name of ["data-ruby-props", "data-ruby-tree", "data-ruby-mount", "data-ruby-key", "data-ruby-scope"]) {
    if (current.hasAttribute(name)) next.setAttribute(name, current.getAttribute(name));
  }
}
