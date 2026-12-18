import test from "node:test";
import assert from "node:assert/strict";
import { createPortalManager, prunePortalManagers } from "../../framework/browser/portal.mjs";
import { commitWithFocus } from "../../framework/browser/focus_ref.mjs";
import { javascriptAdapters } from "../../framework/browser/javascript_adapters.mjs";
import { ownedBy, ownedElements, ownsPortalPlaceholder, portalOwner, setComponentScope } from "../../framework/browser/ownership.mjs";
import { FakeDocument } from "./fake_dom.mjs";

function placeholder(doc, key, { kind = "body", target, content = "", development = false, owner } = {}) {
  const template = doc.createElement("template");
  template.setAttribute("data-ruby-portal", key);
  template.setAttribute("data-ruby-portal-kind", kind);
  if (target !== undefined) template.setAttribute("data-ruby-portal-target", target);
  if (owner !== undefined) template.setAttribute("data-ruby-portal-owner", owner);
  template.setAttribute("data-ruby-portal-content", content);
  if (development) template.setAttribute("data-ruby-portal-development", "true");
  return template;
}

function addTarget(doc, selector) {
  const element = doc.createElement("div");
  if (selector.startsWith(".")) element.setAttribute("class", selector.slice(1));
  else if (selector.startsWith("#")) element.setAttribute("id", selector.slice(1));
  else element.setAttribute("id", selector);
  doc.body.appendChild(element);
  return element;
}

function keyOf(node) {
  if (node.nodeType !== 1) return undefined;
  const marker = node.getAttribute("data-ruby-key");
  if (marker !== null) return `key:${marker}`;
  const id = node.getAttribute("id");
  return id ? `id:${id}` : undefined;
}

function compatibleNodes(oldNode, newNode) {
  if (!oldNode || !newNode || oldNode.nodeType !== newNode.nodeType) return false;
  if (oldNode.nodeType !== 1) return oldNode.nodeType === 3 || oldNode.nodeType === 8;
  return oldNode.tagName === newNode.tagName;
}

function patchElementContents(oldEl, newEl) {
  oldEl.attributes = new Map(newEl.attributes);
  for (const child of [...oldEl.childNodes]) oldEl.removeChild(child);
  while (newEl.firstChild) oldEl.appendChild(newEl.firstChild);
  return oldEl;
}

function patchChildrenHook(onDiscard = () => {}) {
  return (oldBox, newBox) => {
    const oldChildren = [...oldBox.childNodes];
    const unmatchedOld = new Set(oldChildren);
    const matches = new Map();
    for (const newNode of [...newBox.childNodes]) {
      const key = keyOf(newNode);
      const oldNode = [...unmatchedOld].find(old => {
        if (key !== undefined) return keyOf(old) === key && compatibleNodes(old, newNode);
        return keyOf(old) === undefined && compatibleNodes(old, newNode);
      });
      if (!oldNode) continue;
      matches.set(newNode, oldNode);
      unmatchedOld.delete(oldNode);
    }
    for (const oldNode of oldChildren) {
      if (!unmatchedOld.has(oldNode)) continue;
      onDiscard(oldNode);
      oldBox.removeChild(oldNode);
    }
    const desired = [];
    for (const newNode of [...newBox.childNodes]) {
      const oldNode = matches.get(newNode);
      if (!oldNode) {
        newBox.removeChild(newNode);
        desired.push(newNode);
        continue;
      }
      if (oldNode.nodeType === 3 || oldNode.nodeType === 8) {
        if (oldNode.nodeValue !== newNode.nodeValue) oldNode.nodeValue = newNode.nodeValue;
      } else {
        patchElementContents(oldNode, newNode);
      }
      desired.push(oldNode);
    }
    for (const node of [...oldBox.childNodes]) oldBox.removeChild(node);
    for (const node of desired) oldBox.appendChild(node);
    return oldBox;
  };
}

function usePatchChildren(hooks) {
  hooks.patchChildren = patchChildrenHook(node => hooks.detachSubtree?.(node));
  return hooks;
}

function fixture() {
  const doc = new FakeDocument();
  const root = doc.createElement("div");
  root.setAttribute("data-ruby-component", "owner");
  doc.body.appendChild(root);
  const controller = new AbortController();
  const hooks = {
    detached: [],
    mounted: [],
    unmounted: [],
  };
  hooks.detachSubtree = node => hooks.detached.push(node);
  usePatchChildren(hooks);
  hooks.onPortalTargetMounted = target => hooks.mounted.push(target);
  hooks.onPortalTargetUnmounted = target => hooks.unmounted.push(target);
  const manager = createPortalManager({ root, signal: controller.signal, document: doc, hooks });
  const mountPlaceholder = (key, options) => {
    const template = placeholder(doc, key, options);
    root.appendChild(template);
    return template;
  };
  return { doc, root, controller, hooks, manager, mountPlaceholder };
}

function contentBetweenAnchors(target) {
  const children = [...target.childNodes];
  const start = children.find(node => node.nodeType === 8);
  const startIndex = children.indexOf(start);
  const endIndex = children.findIndex((node, index) => index > startIndex && node.nodeType === 8);
  return children.slice(startIndex + 1, endIndex);
}

test("portal mounts content without a wrapper, marks ownership, patches in place, and cleans up on abort", () => {
  const { doc, root, controller, hooks, manager, mountPlaceholder } = fixture();
  const target = addTarget(doc, ".modal");
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".modal",
    content:
      '<span data-ruby-key="a">One</span>' +
      '<span data-ruby-key="b">Two</span>' +
      '<section data-ruby-component="child"><b>Child</b></section>',
  });

  manager.reconcile();

  assert.equal(template.childNodes.length, 0);
  assert.equal(target.childNodes[0].nodeType, 8);
  assert.equal(target.childNodes.at(-1).nodeType, 8);
  const initialNodes = contentBetweenAnchors(target);
  assert.equal(initialNodes.length, 3);
  const [spanA, spanB, childSection] = initialNodes;
  assert.equal(spanA.parentNode, target);
  assert.equal(portalOwner(spanA), root);
  assert.equal(ownedBy(root, spanA), true);
  assert.equal(portalOwner(childSection), undefined);
  assert.equal(portalOwner(childSection.children[0]), undefined);
  assert.equal(ownedBy(root, childSection), false);
  assert.deepEqual(hooks.mounted, [target]);

  template.setAttribute(
    "data-ruby-portal-content",
    '<span data-ruby-key="b">Two updated</span><span data-ruby-key="a">One updated</span>',
  );
  manager.reconcile();

  const reordered = contentBetweenAnchors(target);
  assert.deepEqual(reordered, [spanB, spanA]);
  assert.equal(spanB.textContent, "Two updated");
  assert.equal(spanA.textContent, "One updated");
  assert.equal(portalOwner(childSection), undefined);
  assert.equal(ownedElements(root).includes(childSection), false);
  assert.equal(hooks.detached.includes(childSection), true);

  const start = target.childNodes[0];
  manager.reconcile();
  assert.equal(target.childNodes[0], start);
  assert.deepEqual(contentBetweenAnchors(target), [spanB, spanA]);

  template.setAttribute(
    "data-ruby-portal-content",
    '<span data-ruby-key="a">One updated</span>',
  );
  manager.reconcile();
  assert.deepEqual(contentBetweenAnchors(target), [spanA]);
  assert.equal(portalOwner(spanB), undefined);
  assert.equal(hooks.detached.includes(spanB), true);

  controller.abort();
  assert.deepEqual(target.childNodes, []);
  assert.equal(portalOwner(spanA), undefined);
  assert.deepEqual(ownedElements(root), []);
  assert.equal(hooks.unmounted.includes(target), true);
  assert.equal(hooks.detached.includes(spanA), true);
});

test("portal content patch uses a temporary wrapper between anchors that is removed after patchChildren", () => {
  const { doc, root, hooks, manager, mountPlaceholder } = fixture();
  const target = addTarget(doc, ".temporary-wrapper");
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".temporary-wrapper",
    content: '<span data-ruby-key="a">One</span><span data-ruby-key="b">Two</span>',
  });
  manager.reconcile();
  const [oldA, oldB] = contentBetweenAnchors(target);
  const start = target.childNodes[0];
  const end = target.childNodes.at(-1);
  const calls = [];
  hooks.patchChildren = (oldBox, newBox) => {
    calls.push({
      oldBox,
      oldBoxParent: oldBox.parentNode,
      oldBoxPrevious: oldBox.previousSibling,
      oldBoxNext: oldBox.nextSibling,
      oldBoxConnected: oldBox.isConnected,
      oldChildren: [...oldBox.childNodes],
      oldParents: oldBox.childNodes.map(node => node.parentNode === oldBox),
      newBoxParent: newBox.parentNode,
      newBox,
      newChildren: [...newBox.childNodes],
    });
    for (const node of [...oldBox.childNodes]) oldBox.removeChild(node);
    for (const node of [...newBox.childNodes]) oldBox.appendChild(node);
    return oldBox;
  };

  template.setAttribute(
    "data-ruby-portal-content",
    '<span data-ruby-key="a">One updated</span><span data-ruby-key="c">Three</span>',
  );
  manager.reconcile();

  assert.equal(calls.length, 1);
  const call = calls[0];
  assert.equal(call.oldBoxParent, target);
  assert.equal(call.oldBoxConnected, true);
  assert.equal(call.oldBoxPrevious, start);
  assert.equal(call.oldBoxNext, end);
  assert.deepEqual(call.oldChildren, [oldA, oldB]);
  assert.deepEqual(call.oldParents, [true, true]);
  assert.equal(call.newBoxParent, null);
  assert.deepEqual(call.newChildren.map(node => node.textContent), ["One updated", "Three"]);
  assert.equal(oldA.textContent, "One");
  assert.equal(end.parentNode, target);

  const finalNodes = contentBetweenAnchors(target);
  assert.equal(finalNodes.length, 2);
  assert.equal(finalNodes.every(node => node.tagName === "SPAN" && node.parentNode === target), true);
  assert.equal(finalNodes[0].textContent, "One updated");
  assert.equal(finalNodes[1].textContent, "Three");
  assert.equal(finalNodes.includes(call.oldBox), false);
  assert.equal(call.oldBox.parentNode, null);
  assert.equal(call.newBox.parentNode, null);
  assert.equal(start.nextSibling, finalNodes[0]);
  assert.equal(finalNodes[1].nextSibling, end);
  assert.equal(portalOwner(oldA), undefined);
  assert.equal(portalOwner(oldB), undefined);
  assert.equal(portalOwner(finalNodes[0]), root);
  assert.equal(portalOwner(finalNodes[1]), root);
});

test("portal manager falls back to morphdom with childrenOnly when no patchChildren hook is provided", () => {
  const doc = new FakeDocument();
  const root = doc.createElement("div");
  root.setAttribute("data-ruby-component", "owner");
  doc.body.appendChild(root);
  const target = addTarget(doc, ".fallback");
  const template = placeholder(doc, "fallback", {
    kind: "selector",
    target: ".fallback",
    content: "<span>Before</span>",
  });
  root.appendChild(template);
  const calls = [];
  const morphdom = (oldBox, newBox, options) => {
    calls.push({ oldChildren: [...oldBox.childNodes], newChildren: [...newBox.childNodes], options });
    for (const node of [...oldBox.childNodes]) oldBox.removeChild(node);
    for (const node of [...newBox.childNodes]) oldBox.appendChild(node);
    return oldBox;
  };
  const manager = createPortalManager({ root, document: doc, morphdom, hooks: {} });
  manager.reconcile();
  template.setAttribute("data-ruby-portal-content", "<span>After</span>");
  manager.reconcile();

  assert.equal(calls.length, 1);
  assert.equal(calls[0].options.childrenOnly, true);
  assert.equal(calls[0].oldChildren[0].textContent, "Before");
  assert.equal(calls[0].newChildren[0].textContent, "After");
  assert.deepEqual(contentBetweenAnchors(target).map(node => node.textContent), ["After"]);
});

let morphdomImport = 0;

async function loadRealMorphdom(doc) {
  const previous = globalThis.document;
  globalThis.document = doc;
  try {
    const url = new URL("../../node_modules/morphdom/dist/morphdom-esm.js", import.meta.url);
    return (await import(`${url.href}?test=${++morphdomImport}`)).default;
  } finally {
    if (previous === undefined) delete globalThis.document;
    else globalThis.document = previous;
  }
}

test("portal fallback replaces a top-level unkeyed div with a keyed node using real morphdom", async () => {
  const doc = new FakeDocument();
  const root = doc.createElement("div");
  root.setAttribute("data-ruby-component", "owner");
  doc.body.appendChild(root);
  const target = addTarget(doc, ".real-morphdom");
  const template = placeholder(doc, "real-morphdom", {
    kind: "selector",
    target: ".real-morphdom",
    content: "<div>Old</div>",
  });
  root.appendChild(template);
  const realMorphdom = await loadRealMorphdom(doc);
  const calls = [];
  const hooks = {
    detached: [],
    detachSubtree: node => hooks.detached.push(node),
  };
  const morphdom = (oldBox, newBox, options) => {
    calls.push({ oldBox, newBox, options });
    return realMorphdom(oldBox, newBox, options);
  };
  const manager = createPortalManager({ root, document: doc, morphdom, hooks });
  manager.reconcile();
  const oldDiv = contentBetweenAnchors(target)[0];
  assert.equal(oldDiv.tagName, "DIV");

  template.setAttribute(
    "data-ruby-portal-content",
    '<p data-ruby-key="replacement">New</p>',
  );
  manager.reconcile();

  const patched = contentBetweenAnchors(target);
  assert.equal(patched.length, 1);
  assert.equal(patched[0].tagName, "P");
  assert.equal(patched[0].textContent, "New");
  assert.equal(patched.includes(oldDiv), false);
  assert.equal(oldDiv.parentNode, null);
  assert.equal(hooks.detached.includes(oldDiv), true);
  const call = calls.at(-1);
  assert.equal(call.options.childrenOnly, true);
  assert.equal(typeof call.options.getNodeKey, "function");
  assert.equal(call.options.getNodeKey(call.oldBox), undefined);
  assert.equal(call.options.getNodeKey(call.newBox), undefined);
});

test("portal patch hook failure removes the temporary wrapper and resumes parked nested targets", () => {
  const { doc, root, hooks, manager, mountPlaceholder } = fixture();
  const outerTarget = addTarget(doc, ".throw-outer");
  const nested =
    "<template data-ruby-portal='nested' data-ruby-portal-kind='selector' " +
    "data-ruby-portal-target='.inner' data-ruby-portal-content='<span>Inner</span>'>" +
    "</template>";
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".throw-outer",
    content: "<div class='inner' data-ruby-key='inner'></div>" + nested,
  });
  manager.reconcile();
  const [innerTarget, nestedTemplate] = contentBetweenAnchors(outerTarget);
  assert.equal(contentBetweenAnchors(innerTarget).map(node => node.textContent).join(""), "Inner");

  hooks.patchChildren = () => {
    throw new Error("portal patch failed");
  };
  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div>" +
      nested +
      "<span data-ruby-key='tail'>Tail</span>",
  );
  assert.throws(() => manager.reconcile(), /portal patch failed/);

  assert.deepEqual(contentBetweenAnchors(outerTarget), [innerTarget, nestedTemplate]);
  assert.equal(contentBetweenAnchors(outerTarget).some(node => node.nodeType === 1 && node.tagName === "DIV" && node !== innerTarget), false);
  assert.equal(outerTarget.childNodes.filter(node => node.nodeType === 8).length, 2);
  assert.equal(innerTarget.parentNode, outerTarget);
  assert.equal(contentBetweenAnchors(innerTarget).map(node => node.textContent).join(""), "Inner");

  usePatchChildren(hooks);
  manager.reconcile();
  const recovered = contentBetweenAnchors(outerTarget);
  assert.deepEqual(recovered, [innerTarget, nestedTemplate, recovered[2]]);
  assert.equal(recovered[2].textContent, "Tail");
  assert.equal(portalOwner(recovered[2]), root);
});

test("portal text and comment top-level nodes patch, retarget, and unmount safely", () => {
  const doc = new FakeDocument();
  const root = doc.createElement("div");
  root.setAttribute("data-ruby-component", "owner");
  doc.body.appendChild(root);
  const controller = new AbortController();
  const adapters = javascriptAdapters(root, "[data-ruby-component]", controller.signal, () => {});
  const hooks = { detached: [], mounted: [], unmounted: [] };
  hooks.detachSubtree = node => {
    hooks.detached.push(node);
    adapters.removeSubtree(node);
  };
  usePatchChildren(hooks);
  hooks.onPortalTargetMounted = target => hooks.mounted.push(target);
  hooks.onPortalTargetUnmounted = target => hooks.unmounted.push(target);
  const manager = createPortalManager({ root, signal: controller.signal, document: doc, hooks });
  const firstTarget = addTarget(doc, ".first-text");
  const secondTarget = addTarget(doc, ".second-text");
  const template = placeholder(doc, "outer", {
    kind: "selector",
    target: ".first-text",
    content: "Hello<!-- note --><span data-ruby-key='x'>X</span>",
  });
  root.appendChild(template);
  const contentNodes = target => target.childNodes.slice(1, -1);

  manager.reconcile();
  manager.reconcile();
  const initial = contentNodes(firstTarget);
  assert.equal(initial.length, 3);
  assert.equal(initial[0].nodeType, 3);
  assert.equal(initial[1].nodeType, 8);
  const span = initial[2];
  assert.equal(portalOwner(span), root);

  template.setAttribute(
    "data-ruby-portal-content",
    "Hello 2<!-- note 2 --><span data-ruby-key='x'>X2</span>",
  );
  manager.reconcile();
  assert.equal(contentNodes(firstTarget)[0].textContent, "Hello 2");
  assert.equal(contentNodes(firstTarget)[1].nodeValue, " note 2 ");
  assert.equal(span.textContent, "X2");
  assert.equal(portalOwner(span), root);

  template.setAttribute("data-ruby-portal-content", "<span data-ruby-key='x'>X3</span>");
  manager.reconcile();
  const single = contentNodes(firstTarget);
  assert.deepEqual(single, [span]);
  assert.equal(span.textContent, "X3");
  assert.equal(portalOwner(span), root);

  template.setAttribute(
    "data-ruby-portal-content",
    "Tail<!-- tail --><span data-ruby-key='x'>X4</span>",
  );
  manager.reconcile();
  assert.equal(contentNodes(firstTarget)[0].textContent, "Tail");
  assert.equal(contentNodes(firstTarget).length, 3);

  template.setAttribute("data-ruby-portal-target", ".second-text");
  template.setAttribute("data-ruby-portal-content", "Moved<!-- moved -->");
  manager.reconcile();

  assert.deepEqual(firstTarget.childNodes, []);
  assert.equal(portalOwner(span), undefined);
  assert.equal(hooks.unmounted.includes(firstTarget), true);
  const moved = contentNodes(secondTarget);
  assert.equal(moved.length, 2);
  assert.equal(moved[0].textContent, "Moved");
  assert.equal(moved[1].nodeType, 8);

  assert.doesNotThrow(() => controller.abort());
  assert.deepEqual(secondTarget.childNodes, []);
  assert.equal(hooks.unmounted.includes(secondTarget), true);
});

test("portal patches unkeyed positional content when markup changes", () => {
  const { doc, hooks, manager, mountPlaceholder } = fixture();
  const target = addTarget(doc, ".slot");
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".slot",
    content: "<p>A</p><p>B</p>",
  });
  manager.reconcile();
  const [first, second] = contentBetweenAnchors(target);

  template.setAttribute("data-ruby-portal-content", "<p>A2</p><p>B2</p>");
  manager.reconcile();

  assert.deepEqual(contentBetweenAnchors(target), [first, second]);
  assert.equal(first.textContent, "A2");
  assert.equal(second.textContent, "B2");
});

test("missing targets warn once in development and reset after a successful mount or target change", () => {
  const { doc, root, manager, mountPlaceholder } = fixture();
  const template = mountPlaceholder("missing", {
    kind: "selector",
    target: ".missing",
    content: "<span>Hello</span>",
    development: true,
  });
  const warnings = [];
  const originalWarn = console.warn;
  console.warn = message => warnings.push(message);
  try {
    manager.reconcile();
    manager.reconcile();
    assert.equal(warnings.length, 1);
    assert.match(String(warnings[0]), /^Facet warning:/);
    assert.equal(template.childNodes.length, 0);

    const target = addTarget(doc, ".missing");
    manager.reconcile();
    assert.equal(warnings.length, 1);
    assert.equal(contentBetweenAnchors(target).map(node => node.textContent).join(""), "Hello");
    assert.equal(portalOwner(contentBetweenAnchors(target)[0]), root);

    doc.body.removeChild(target);
    manager.prune();
    assert.deepEqual(contentBetweenAnchors(target), []);

    manager.reconcile();
    assert.equal(warnings.length, 2);

    template.setAttribute("data-ruby-portal-target", ".other-missing");
    manager.reconcile();
    assert.equal(warnings.length, 3);

    const other = addTarget(doc, ".other-missing");
    manager.reconcile();
    template.setAttribute("data-ruby-portal-target", ".third-missing");
    manager.reconcile();
    assert.equal(warnings.length, 4);
    assert.deepEqual(contentBetweenAnchors(other), []);
  } finally {
    console.warn = originalWarn;
  }
});

test("missing targets never warn in production", () => {
  const { manager, mountPlaceholder } = fixture();
  mountPlaceholder("missing", { kind: "selector", target: ".missing", content: "Hello" });
  const warnings = [];
  const originalWarn = console.warn;
  console.warn = message => warnings.push(message);
  try {
    manager.reconcile();
    manager.reconcile();
    assert.equal(warnings.length, 0);
  } finally {
    console.warn = originalWarn;
  }
});

test("target changes and replacement mounts fresh content and removes old anchors", () => {
  const { doc, manager, mountPlaceholder } = fixture();
  const first = addTarget(doc, ".first");
  const second = addTarget(doc, ".second");
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".first",
    content: "<span>First</span>",
  });
  manager.reconcile();
  const oldSpan = contentBetweenAnchors(first)[0];

  template.setAttribute("data-ruby-portal-target", ".second");
  template.setAttribute("data-ruby-portal-content", "<span>Second</span>");
  manager.reconcile();

  assert.deepEqual(first.childNodes, []);
  assert.equal(portalOwner(oldSpan), undefined);
  const newSpan = contentBetweenAnchors(second)[0];
  assert.notEqual(newSpan, oldSpan);
  assert.equal(newSpan.textContent, "Second");

  const replacement = doc.createElement("div");
  replacement.setAttribute("class", "second");
  doc.body.removeChild(second);
  doc.body.appendChild(replacement);
  template.setAttribute("data-ruby-portal-content", "<span>Again</span>");
  manager.reconcile();

  assert.deepEqual(second.childNodes, []);
  assert.equal(portalOwner(newSpan), undefined);
  const recreated = contentBetweenAnchors(replacement)[0];
  assert.equal(recreated.textContent, "Again");
});

test("textual target changes to the same element patch in place while a different element remounts", () => {
  const { doc, root, hooks, manager, mountPlaceholder } = fixture();
  const target = doc.createElement("div");
  target.setAttribute("id", "modal");
  target.setAttribute("class", "modal");
  doc.body.appendChild(target);
  const template = mountPlaceholder("ambiguous", {
    kind: "selector",
    target: "#modal",
    content:
      "<button data-ruby-key='field'>old</button>" +
      "<section data-ruby-component='nested'><b>Nested</b></section>",
  });
  manager.reconcile();
  const [button, nested] = contentBetweenAnchors(target);
  assert.equal(portalOwner(button), root);
  assert.equal(portalOwner(nested), undefined);

  let focusCalls = 0;
  button.focus = () => {
    focusCalls++;
    button.focused = true;
  };
  button.focused = false;
  doc.activeElement = button;
  template.setAttribute("data-ruby-portal-target", ".modal");
  commitWithFocus(root, { aborted: false }, () => "", () => manager.reconcile(), button);

  assert.equal(contentBetweenAnchors(target)[0], button);
  assert.equal(contentBetweenAnchors(target)[1], nested);
  assert.equal(button.focused, true);
  assert.equal(focusCalls, 1);
  assert.equal(hooks.detached.length, 0);
  assert.equal(hooks.unmounted.length, 0);

  template.setAttribute("data-ruby-portal-kind", "id");
  template.setAttribute("data-ruby-portal-target", "modal");
  template.setAttribute(
    "data-ruby-portal-content",
    "<button data-ruby-key='field'>new</button>" +
      "<section data-ruby-component='nested'><b>Nested updated</b></section>",
  );
  manager.reconcile();

  assert.equal(contentBetweenAnchors(target)[0], button);
  assert.equal(contentBetweenAnchors(target)[1], nested);
  assert.equal(button.textContent, "new");
  assert.equal(nested.children[0].textContent, "Nested updated");
  assert.equal(hooks.detached.length, 0);
  assert.equal(hooks.unmounted.length, 0);

  const other = addTarget(doc, ".other");
  template.setAttribute("data-ruby-portal-kind", "selector");
  template.setAttribute("data-ruby-portal-target", ".other");
  template.setAttribute("data-ruby-portal-content", "<button data-ruby-key='field'>fresh</button>");
  manager.reconcile();

  assert.equal(target.childNodes.length, 0);
  assert.equal(portalOwner(button), undefined);
  assert.equal(hooks.detached.includes(button), true);
  assert.equal(hooks.detached.includes(nested), true);
  assert.equal(hooks.unmounted.includes(target), true);
  const fresh = contentBetweenAnchors(other)[0];
  assert.notEqual(fresh, button);
  assert.equal(fresh.textContent, "fresh");
  assert.equal(portalOwner(fresh), root);
});

test("body and id targets mount direct content", () => {
  const { doc, root, manager, mountPlaceholder } = fixture();
  const slot = doc.createElement("section");
  slot.setAttribute("id", "slot");
  doc.body.appendChild(slot);
  const decoy = doc.createElement("section");
  decoy.setAttribute("id", "slot-other");
  doc.body.appendChild(decoy);
  mountPlaceholder("body-portal", { content: "<span>Body</span>" });
  mountPlaceholder("id-portal", { kind: "id", target: "slot", content: "<span>ID</span>" });

  manager.reconcile();

  const bodyNodes = [...doc.body.childNodes];
  const bodies = bodyNodes.filter(node => node.nodeType === 1 && node.textContent === "Body");
  assert.equal(bodies.length, 1);
  assert.equal(bodyNodes.filter(node => node.nodeType === 8).length >= 2, true);
  assert.equal(portalOwner(bodies[0]), root);
  const idSpan = contentBetweenAnchors(slot)[0];
  assert.equal(idSpan.textContent, "ID");
  assert.equal(portalOwner(idSpan), root);
});

test("nested portals unmount recursively and retry missing inner targets when outer content is unchanged", () => {
  const { doc, manager, mountPlaceholder } = fixture();
  const outer = addTarget(doc, ".outer");
  const outerContent =
    "<span>Outer</span>" +
    "<template data-ruby-portal='nested' data-ruby-portal-kind='selector' " +
    "data-ruby-portal-target='.inner' data-ruby-portal-content='Inner'>" +
    "</template>";
  mountPlaceholder("outer", { kind: "selector", target: ".outer", content: outerContent });

  manager.reconcile();
  const outerNodes = contentBetweenAnchors(outer);
  assert.equal(outerNodes[0].textContent, "Outer");
  const inner = addTarget(doc, ".inner");

  manager.reconcile();
  assert.equal(contentBetweenAnchors(outer)[0], outerNodes[0]);
  const innerNodes = contentBetweenAnchors(inner);
  assert.equal(innerNodes.map(node => node.textContent).join(""), "Inner");
  const oldInnerNode = innerNodes[0];

  doc.body.removeChild(outer);
  manager.prune();
  assert.deepEqual(inner.childNodes, []);
  assert.equal(portalOwner(oldInnerNode), undefined);

  doc.body.appendChild(outer);
  manager.reconcile();
  const freshOuterNodes = contentBetweenAnchors(outer);
  assert.notEqual(freshOuterNodes[0], outerNodes[0]);
  const freshInnerNodes = contentBetweenAnchors(inner);
  assert.notEqual(freshInnerNodes[0], oldInnerNode);
  assert.equal(freshInnerNodes.map(node => node.textContent).join(""), "Inner");
});

test("malformed selectors throw a clear error without missing-target warnings", () => {
  const { manager, mountPlaceholder } = fixture();
  mountPlaceholder("broken", {
    kind: "selector",
    target: ".broken[",
    content: "Bad",
    development: true,
  });
  const warnings = [];
  const originalWarn = console.warn;
  console.warn = message => warnings.push(message);
  try {
    assert.throws(
      () => manager.reconcile(),
      error => error instanceof Error && /Invalid Portal selector/.test(error.message),
    );
    assert.equal(warnings.length, 0);
  } finally {
    console.warn = originalWarn;
  }
});

test("outer portal content patches preserve a nested portal targeting content inside it", () => {
  const { doc, root, hooks, manager, mountPlaceholder } = fixture();
  const outer = addTarget(doc, ".outer");
  const nested = content =>
    "<template data-ruby-portal='nested' data-ruby-portal-kind='selector' " +
    `data-ruby-portal-target='.inner' data-ruby-portal-content='${content}'>` +
    "</template>";
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".outer",
    content: "<div class='inner' data-ruby-key='inner'></div>" + nested("<span>Inner</span>"),
  });

  manager.reconcile();

  const innerTarget = contentBetweenAnchors(outer).find(
    node => node.nodeType === 1 && node.getAttribute("class") === "inner",
  );
  assert.ok(innerTarget);
  const innerContent = contentBetweenAnchors(innerTarget)[0];
  assert.equal(innerContent.textContent, "Inner");
  assert.equal(portalOwner(innerTarget), root);
  assert.equal(portalOwner(innerContent), root);

  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div>" +
      nested("<span>Inner</span>") +
      "<span data-ruby-key='tail'>Tail</span>",
  );
  manager.reconcile();

  assert.equal(portalOwner(innerTarget), root);
  assert.equal(portalOwner(innerContent), root);
  assert.deepEqual(contentBetweenAnchors(innerTarget), [innerContent]);
  assert.equal(innerContent.parentNode, innerTarget);
  assert.equal(innerContent.textContent, "Inner");
  assert.equal(innerTarget.childNodes.filter(node => node.nodeType === 8).length, 2);

  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div>" +
      nested("<span>Inner updated</span>") +
      "<span data-ruby-key='tail'>Tail 2</span>",
  );
  manager.reconcile();

  assert.deepEqual(contentBetweenAnchors(innerTarget), [innerContent]);
  assert.equal(innerContent.textContent, "Inner updated");
  assert.equal(innerTarget.childNodes.filter(node => node.nodeType === 8).length, 2);
  assert.equal(portalOwner(innerContent), root);

  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div><span data-ruby-key='tail'>Tail 3</span>",
  );
  manager.reconcile();

  assert.deepEqual(innerTarget.childNodes, []);
  assert.equal(portalOwner(innerContent), undefined);
  assert.equal(hooks.unmounted.includes(innerTarget), true);

  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div>",
  );
  manager.reconcile();
  assert.deepEqual(innerTarget.childNodes, []);
  assert.equal(contentBetweenAnchors(outer).filter(node => node.nodeType === 8).length, 0);
});

test("outer portal patch removing a nested portal target unmounts it and allows a fresh mount", () => {
  const { doc, root, hooks, manager, mountPlaceholder } = fixture();
  const outer = addTarget(doc, ".outer");
  const nested =
    "<template data-ruby-portal='nested' data-ruby-portal-kind='selector' " +
    "data-ruby-portal-target='.inner' data-ruby-portal-content='<span>Inner</span>'>" +
    "</template>";
  const template = mountPlaceholder("outer", {
    kind: "selector",
    target: ".outer",
    content: "<div class='inner' data-ruby-key='inner'></div>" + nested,
  });

  manager.reconcile();
  const oldTarget = contentBetweenAnchors(outer).find(
    node => node.nodeType === 1 && node.getAttribute("class") === "inner",
  );
  const oldContent = contentBetweenAnchors(oldTarget)[0];
  assert.equal(oldContent.textContent, "Inner");

  template.setAttribute(
    "data-ruby-portal-content",
    "<span data-ruby-key='replacement'>No target</span>" + nested,
  );
  manager.reconcile();

  assert.deepEqual(oldTarget.childNodes, []);
  assert.equal(portalOwner(oldContent), undefined);
  assert.equal(hooks.unmounted.includes(oldTarget), true);
  assert.deepEqual(contentBetweenAnchors(outer).map(node => node.textContent).join(""), "No target");

  template.setAttribute(
    "data-ruby-portal-content",
    "<div class='inner' data-ruby-key='inner'></div>" + nested,
  );
  manager.reconcile();

  const newTarget = contentBetweenAnchors(outer).find(
    node => node.nodeType === 1 && node.getAttribute("class") === "inner",
  );
  assert.ok(newTarget);
  assert.notEqual(newTarget, oldTarget);
  const newContent = contentBetweenAnchors(newTarget)[0];
  assert.notEqual(newContent, oldContent);
  assert.equal(newContent.textContent, "Inner");
  assert.equal(portalOwner(newTarget), root);
  assert.equal(portalOwner(newContent), root);
});

test("outer portal content patches preserve portals owned by a nested component manager", () => {
  const doc = new FakeDocument();
  const outerRoot = doc.createElement("div");
  outerRoot.setAttribute("data-ruby-component", "outer-owner");
  doc.body.appendChild(outerRoot);
  const outerTarget = addTarget(doc, ".outer");
  const outerHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(outerHooks);
  const outerTemplate = placeholder(doc, "outer", {
    kind: "selector",
    target: ".outer",
    content:
      "<section data-ruby-component='inner-owner'>" +
      "<template data-ruby-portal='inner' data-ruby-portal-kind='selector' " +
      "data-ruby-portal-target='.inner' data-ruby-portal-content='<span>Inner</span>'>" +
      "</template>" +
      "</section>" +
      "<div class='inner' data-ruby-key='inner'></div>",
  });
  outerRoot.appendChild(outerTemplate);
  const outerManager = createPortalManager({ root: outerRoot, document: doc, hooks: outerHooks });

  outerManager.reconcile();
  const innerRoot = contentBetweenAnchors(outerTarget).find(
    node => node.nodeType === 1 && node.getAttribute("data-ruby-component") === "inner-owner",
  );
  const innerTarget = contentBetweenAnchors(outerTarget).find(
    node => node.nodeType === 1 && node.getAttribute("class") === "inner",
  );
  assert.ok(innerRoot);
  assert.ok(innerTarget);
  assert.equal(portalOwner(innerRoot), undefined);
  assert.equal(portalOwner(innerTarget), outerRoot);

  const controller = new AbortController();
  const innerHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(innerHooks);
  const innerManager = createPortalManager({
    root: innerRoot,
    signal: controller.signal,
    document: doc,
    hooks: innerHooks,
  });
  innerManager.reconcile();

  const innerContent = contentBetweenAnchors(innerTarget)[0];
  assert.equal(innerContent.textContent, "Inner");
  assert.equal(portalOwner(innerContent), innerRoot);

  outerTemplate.setAttribute(
    "data-ruby-portal-content",
    "<section data-ruby-component='inner-owner'>" +
      "<template data-ruby-portal='inner' data-ruby-portal-kind='selector' " +
      "data-ruby-portal-target='.inner' data-ruby-portal-content='<span>Inner</span>'>" +
      "</template>" +
      "</section>" +
      "<div class='inner' data-ruby-key='inner'></div>" +
      "<span data-ruby-key='tail'>Tail</span>",
  );
  outerManager.reconcile();

  assert.deepEqual(contentBetweenAnchors(innerTarget), [innerContent]);
  assert.equal(innerContent.parentNode, innerTarget);
  assert.equal(innerContent.textContent, "Inner");
  assert.equal(innerTarget.childNodes.filter(node => node.nodeType === 8).length, 2);
  assert.equal(portalOwner(innerTarget), outerRoot);
  assert.equal(portalOwner(innerContent), innerRoot);

  innerManager.reconcile();
  assert.deepEqual(contentBetweenAnchors(innerTarget), [innerContent]);
  assert.equal(portalOwner(innerContent), innerRoot);

  controller.abort();
  assert.deepEqual(innerTarget.childNodes, []);
  assert.equal(portalOwner(innerContent), undefined);
});

test("portal placeholders belong to the component scope that authored them across nested component roots", () => {
  const doc = new FakeDocument();
  const outsideTarget = addTarget(doc, ".modal-outside");
  const wrapperTarget = addTarget(doc, ".wrapper-own");
  const modalRoot = doc.createElement("section");
  modalRoot.setAttribute("data-ruby-component", "modal");
  const wrapperRoot = doc.createElement("div");
  wrapperRoot.setAttribute("data-ruby-component", "wrapper");
  modalRoot.appendChild(wrapperRoot);
  doc.body.appendChild(modalRoot);
  const insideTarget = doc.createElement("div");
  insideTarget.setAttribute("class", "inside-wrapper");
  wrapperRoot.appendChild(insideTarget);
  setComponentScope(modalRoot, "_modal");
  setComponentScope(wrapperRoot, "_modal_wrapper");

  const modalOutside = placeholder(doc, "_modal_outside", {
    kind: "selector",
    target: ".modal-outside",
    content: "<span>Modal outside</span>",
    owner: "_modal",
  });
  const modalInside = placeholder(doc, "_modal_inside", {
    kind: "selector",
    target: ".inside-wrapper",
    content: "<span>Modal inside</span>",
    owner: "_modal",
  });
  const wrapperOwn = placeholder(doc, "_modal_wrapper_own", {
    kind: "selector",
    target: ".wrapper-own",
    content: "<span>Wrapper own</span>",
    owner: "_modal_wrapper",
  });
  wrapperRoot.appendChild(modalOutside);
  wrapperRoot.appendChild(modalInside);
  wrapperRoot.appendChild(wrapperOwn);

  const modalHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(modalHooks);
  const wrapperHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(wrapperHooks);
  const modalManager = createPortalManager({ root: modalRoot, document: doc, hooks: modalHooks });
  const wrapperManager = createPortalManager({ root: wrapperRoot, document: doc, hooks: wrapperHooks });

  assert.equal(ownsPortalPlaceholder(modalRoot, modalOutside), true);
  assert.equal(ownsPortalPlaceholder(wrapperRoot, modalOutside), false);
  assert.equal(ownsPortalPlaceholder(modalRoot, wrapperOwn), false);
  assert.equal(ownsPortalPlaceholder(wrapperRoot, wrapperOwn), true);

  wrapperManager.reconcile();
  assert.equal(contentBetweenAnchors(outsideTarget).length, 0);
  assert.equal(contentBetweenAnchors(insideTarget).length, 0);
  const wrapperContent = contentBetweenAnchors(wrapperTarget);
  assert.equal(wrapperContent.length, 1);
  assert.equal(wrapperContent[0].textContent, "Wrapper own");
  assert.equal(portalOwner(wrapperContent[0]), wrapperRoot);

  modalManager.reconcile();
  const outsideContent = contentBetweenAnchors(outsideTarget);
  assert.equal(outsideContent.length, 1);
  assert.equal(outsideContent[0].textContent, "Modal outside");
  assert.equal(portalOwner(outsideContent[0]), modalRoot);
  assert.equal(ownedBy(modalRoot, outsideContent[0]), true);
  assert.equal(ownedBy(wrapperRoot, outsideContent[0]), false);

  const insideContent = contentBetweenAnchors(insideTarget);
  assert.equal(insideContent.length, 1);
  assert.equal(insideContent[0].textContent, "Modal inside");
  assert.equal(portalOwner(insideContent[0]), modalRoot);
  assert.equal(ownedBy(modalRoot, insideContent[0]), true);
  assert.equal(ownedBy(wrapperRoot, insideContent[0]), false);
  assert.equal(insideTarget.parentNode, wrapperRoot);

  wrapperManager.reconcile();
  assert.equal(contentBetweenAnchors(wrapperTarget)[0], wrapperContent[0]);
  assert.equal(contentBetweenAnchors(outsideTarget)[0], outsideContent[0]);
  assert.equal(portalOwner(outsideContent[0]), modalRoot);

  wrapperManager.unmountAll();
  assert.equal(contentBetweenAnchors(wrapperTarget).length, 0);
  assert.equal(contentBetweenAnchors(outsideTarget)[0], outsideContent[0]);
  modalManager.unmountAll();
  assert.equal(contentBetweenAnchors(outsideTarget).length, 0);
  assert.equal(contentBetweenAnchors(insideTarget).length, 0);
});

test("portal placeholders claim by explicit authoring owner across unregistered nested component roots", () => {
  const doc = new FakeDocument();
  const ancestorTarget = addTarget(doc, ".ancestor-slot");
  const childTarget = addTarget(doc, ".child-slot");

  const parentRoot = doc.createElement("section");
  parentRoot.setAttribute("data-ruby-component", "parent");
  doc.body.appendChild(parentRoot);
  setComponentScope(parentRoot, "_parent");

  const childRoot = doc.createElement("div");
  childRoot.setAttribute("data-ruby-component", "child");
  parentRoot.appendChild(childRoot);

  const parentInsideChild = placeholder(doc, "_parent_inside_child", {
    kind: "selector",
    target: ".ancestor-slot",
    content: "<span>From parent</span>",
    owner: "_parent",
  });
  const childOwn = placeholder(doc, "_parent_child_own", {
    kind: "selector",
    target: ".child-slot",
    content: "<span>From child</span>",
    owner: "_parent_child",
  });
  childRoot.appendChild(parentInsideChild);
  childRoot.appendChild(childOwn);

  const parentHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(parentHooks);
  const childHooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(childHooks);
  const parentManager = createPortalManager({ root: parentRoot, document: doc, hooks: parentHooks });
  const childManager = createPortalManager({ root: childRoot, document: doc, hooks: childHooks });

  assert.equal(ownsPortalPlaceholder(parentRoot, parentInsideChild), true);
  assert.equal(ownsPortalPlaceholder(parentRoot, childOwn), false);
  assert.equal(ownsPortalPlaceholder(childRoot, parentInsideChild), false);
  assert.equal(ownsPortalPlaceholder(childRoot, childOwn), false);

  parentManager.reconcile();

  const ancestorContent = contentBetweenAnchors(ancestorTarget);
  assert.equal(ancestorContent.length, 1);
  assert.equal(ancestorContent[0].textContent, "From parent");
  assert.equal(portalOwner(ancestorContent[0]), parentRoot);
  assert.deepEqual(contentBetweenAnchors(childTarget), []);

  setComponentScope(childRoot, "_parent_child");
  assert.equal(ownsPortalPlaceholder(parentRoot, childOwn), false);
  assert.equal(ownsPortalPlaceholder(childRoot, childOwn), true);

  childManager.reconcile();
  const childContent = contentBetweenAnchors(childTarget);
  assert.equal(childContent.length, 1);
  assert.equal(childContent[0].textContent, "From child");
  assert.equal(portalOwner(childContent[0]), childRoot);

  parentManager.reconcile();
  assert.deepEqual(contentBetweenAnchors(childTarget), [childContent[0]]);
  assert.equal(contentBetweenAnchors(ancestorTarget)[0], ancestorContent[0]);
  assert.equal(portalOwner(childContent[0]), childRoot);
});

test("portal manager uses its explicit component scope across unregistered nested roots", () => {
  const doc = new FakeDocument();
  const target = addTarget(doc, ".scope-slot");
  const parentRoot = doc.createElement("section");
  parentRoot.setAttribute("data-ruby-component", "parent");
  doc.body.appendChild(parentRoot);
  const childRoot = doc.createElement("div");
  childRoot.setAttribute("data-ruby-component", "child");
  parentRoot.appendChild(childRoot);
  const template = placeholder(doc, "_parent_scope_portal", {
    kind: "selector",
    target: ".scope-slot",
    content: "<span>Scoped</span>",
    owner: "_parent_scope",
  });
  childRoot.appendChild(template);
  const controller = new AbortController();
  const hooks = { detached: [], mounted: [], unmounted: [] };
  usePatchChildren(hooks);
  const manager = createPortalManager({
    root: parentRoot,
    signal: controller.signal,
    document: doc,
    hooks,
    scope: "_parent_scope",
  });
  try {
    manager.reconcile();
    const content = contentBetweenAnchors(target);
    assert.equal(content.length, 1);
    assert.equal(content[0].textContent, "Scoped");
    assert.equal(portalOwner(content[0]), parentRoot);
  } finally {
    controller.abort();
  }
});

test("prunePortalManagers unmounts removed targets across managers", () => {
  const first = fixture();
  const second = fixture();
  const firstTarget = addTarget(first.doc, ".first-slot");
  const secondTarget = addTarget(second.doc, ".second-slot");
  first.mountPlaceholder("first-slot", {
    kind: "selector",
    target: ".first-slot",
    content: "<span>First</span>",
  });
  second.mountPlaceholder("second-slot", {
    kind: "selector",
    target: ".second-slot",
    content: "<span>Second</span>",
  });
  first.manager.reconcile();
  second.manager.reconcile();
  const firstSpan = contentBetweenAnchors(firstTarget)[0];
  const secondSpan = contentBetweenAnchors(secondTarget)[0];

  second.doc.body.removeChild(secondTarget);
  prunePortalManagers();
  assert.deepEqual(secondTarget.childNodes, []);
  assert.equal(portalOwner(secondSpan), undefined);
  assert.equal(contentBetweenAnchors(firstTarget)[0], firstSpan);
  assert.equal(first.hooks.unmounted.includes(firstTarget), false);
  assert.equal(second.hooks.unmounted.includes(secondTarget), true);

  first.controller.abort();
  second.controller.abort();
});
