const scopes = new WeakMap();
let nextScope = 0;

function scopeFor(root) {
  const source = root.dataset.rubyTree;
  if (source === undefined) return;
  const current = scopes.get(root);
  if (current?.source === source) return current;
  const scope = { source, id: String(nextScope++), records: JSON.parse(source) };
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
      const [opening, body] = scope.records[part];
      markup += `${opening} data-ruby-mount="${scope.id}:${part}"${renderTemplate(body, scope)}`;
    }
  }
  return markup;
}

export function mountProps(root) {
  const reference = referenceFor(root);
  const scope = reference?.scope ?? scopeFor(root);
  if (!scope) return root.dataset.rubyProps;

  const props = reference ? scope.records[reference.index][2] : JSON.parse(root.dataset.rubyProps);
  if (props.children?.[0] !== 2) return reference ? JSON.stringify(props) : root.dataset.rubyProps;
  const children = renderTemplate(props.children[1], scope);
  return JSON.stringify({ ...props, children: [true, children] });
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
  for (const name of ["data-ruby-props", "data-ruby-tree", "data-ruby-mount"]) {
    if (current.hasAttribute(name)) next.setAttribute(name, current.getAttribute(name));
  }
}
