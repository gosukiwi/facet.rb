import test from "node:test";
import assert from "node:assert/strict";
import { patchRange } from "../../framework/browser/range_patch.mjs";
import { FakeDocument, parseHtml } from "./fake_dom.mjs";

function parseNodes(doc, markup) {
  return [...parseHtml(doc, markup).childNodes];
}

function setup() {
  const doc = new FakeDocument();
  const target = doc.createElement("div");
  doc.body.appendChild(target);
  const anchors = { start: doc.createComment(""), end: doc.createComment("") };
  target.appendChild(anchors.start);
  target.appendChild(anchors.end);
  return { doc, target, anchors };
}

function mount({ doc, target, anchors }, markup) {
  const nodes = parseNodes(doc, markup);
  for (const node of nodes) target.insertBefore(node, anchors.end);
  return nodes;
}

function contentBetween(target, anchors) {
  const result = [];
  for (let node = anchors.start.nextSibling; node && node !== anchors.end; node = node.nextSibling) {
    result.push(node);
  }
  return result;
}

function patchHook() {
  return (oldEl, newEl) => {
    oldEl.attributes = new Map(newEl.attributes);
    for (const child of [...oldEl.childNodes]) oldEl.removeChild(child);
    while (newEl.firstChild) oldEl.appendChild(newEl.firstChild);
    return oldEl;
  };
}

test("keyed reorder preserves element identity and updates text", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldA, oldB] = mount(
    fixture,
    '<span data-ruby-key="a">One</span><span data-ruby-key="b">Two</span>',
  );
  const newNodes = parseNodes(
    doc,
    '<span data-ruby-key="b">Two updated</span><span data-ruby-key="a">One updated</span>',
  );
  const discarded = [];

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldA, oldB],
    newNodes,
    patchElement: patchHook(),
    onDiscard: node => discarded.push(node),
  });

  assert.deepEqual(result, [oldB, oldA]);
  assert.deepEqual(contentBetween(target, anchors), [oldB, oldA]);
  assert.equal(oldA.textContent, "One updated");
  assert.equal(oldB.textContent, "Two updated");
  assert.deepEqual(discarded, []);
  assert.equal(anchors.start.parentNode, target);
  assert.equal(anchors.end.parentNode, target);
});

test("duplicate shared key occurrences stay distinct", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldFirst, oldSecond] = mount(
    fixture,
    '<p data-ruby-key="pair">first</p><p data-ruby-key="pair">second</p>',
  );
  const newNodes = parseNodes(
    doc,
    '<p data-ruby-key="pair">first updated</p><p data-ruby-key="pair">second updated</p>',
  );

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldFirst, oldSecond],
    newNodes,
    patchElement: patchHook(),
    onDiscard: () => assert.fail("no old nodes should be discarded"),
  });

  assert.deepEqual(result, [oldFirst, oldSecond]);
  assert.equal(oldFirst.textContent, "first updated");
  assert.equal(oldSecond.textContent, "second updated");
});

test("unkeyed positional matching ignores keyed siblings", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldP1, oldKeyed, oldP2] = mount(
    fixture,
    '<p>A</p><span data-ruby-key="banner">B</span><p>C</p>',
  );
  const newNodes = parseNodes(
    doc,
    '<span data-ruby-key="banner">B2</span><p>A2</p><p>C2</p>',
  );

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldP1, oldKeyed, oldP2],
    newNodes,
    patchElement: patchHook(),
    onDiscard: () => assert.fail("no old nodes should be discarded"),
  });

  assert.deepEqual(result, [oldKeyed, oldP1, oldP2]);
  assert.equal(oldKeyed.textContent, "B2");
  assert.equal(oldP1.textContent, "A2");
  assert.equal(oldP2.textContent, "C2");
});

test("id keyed elements match across reorder", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldOne, oldTwo] = mount(
    fixture,
    '<span id="one">One</span><span id="two">Two</span>',
  );
  const newNodes = parseNodes(
    doc,
    '<span id="two">Two updated</span><span id="one">One updated</span>',
  );

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldOne, oldTwo],
    newNodes,
    patchElement: patchHook(),
    onDiscard: () => assert.fail("no old nodes should be discarded"),
  });

  assert.deepEqual(result, [oldTwo, oldOne]);
  assert.equal(oldTwo.textContent, "Two updated");
  assert.equal(oldOne.textContent, "One updated");
});

test("incompatible replacements and unmatched old nodes call onDiscard before removal", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldDiv, oldSpan] = mount(
    fixture,
    '<div data-ruby-key="x">Old</div><span>Removed</span>',
  );
  const newNodes = parseNodes(doc, '<p data-ruby-key="x">New</p>');
  const discarded = [];
  const parentsAtDiscard = [];

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldDiv, oldSpan],
    newNodes,
    patchElement: patchHook(),
    onDiscard: node => {
      discarded.push(node);
      parentsAtDiscard.push(node.parentNode);
    },
  });

  assert.deepEqual(result, newNodes);
  assert.deepEqual(contentBetween(target, anchors), newNodes);
  assert.deepEqual(discarded, [oldDiv, oldSpan]);
  assert.deepEqual(parentsAtDiscard, [target, target]);
  assert.equal(oldDiv.parentNode, null);
  assert.equal(oldSpan.parentNode, null);
});

test("patchElement replacement calls onDiscard and removes the old element", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldFirst, oldSecond] = mount(fixture, "<p>A</p><p>B</p>");
  const newNodes = parseNodes(doc, "<p>A2</p><p>B2</p>");
  const replacement = doc.createElement("section");
  replacement.textContent = "Replacement";
  const discarded = [];
  const parentsAtDiscard = [];

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldFirst, oldSecond],
    newNodes,
    patchElement: (oldEl) => (oldEl === oldFirst ? replacement : oldEl),
    onDiscard: node => {
      discarded.push(node);
      parentsAtDiscard.push(node.parentNode);
    },
  });

  assert.deepEqual(result, [replacement, oldSecond]);
  assert.deepEqual(contentBetween(target, anchors), [replacement, oldSecond]);
  assert.deepEqual(discarded, [oldFirst]);
  assert.deepEqual(parentsAtDiscard, [target]);
  assert.equal(oldFirst.parentNode, null);
});

test("matched text and comment nodes update in place", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [oldText, oldComment] = mount(fixture, "Hello<!-- note -->");
  const [newText, newComment] = parseNodes(doc, "Hello 2<!-- note 2 -->");

  const result = patchRange({
    target,
    anchors,
    oldNodes: [oldText, oldComment],
    newNodes: [newText, newComment],
    patchElement: () => assert.fail("text and comment nodes must not be patched as elements"),
    onDiscard: () => assert.fail("no old nodes should be discarded"),
  });

  assert.deepEqual(result, [oldText, oldComment]);
  assert.deepEqual(contentBetween(target, anchors), [oldText, oldComment]);
  assert.equal(oldText.nodeValue, "Hello 2");
  assert.equal(oldText.data, "Hello 2");
  assert.equal(oldComment.nodeValue, " note 2 ");
  assert.equal(oldComment.data, " note 2 ");
});

test("nodes are placed between anchors without moving already positioned nodes", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const before = doc.createElement("i");
  target.insertBefore(before, anchors.start);
  const after = doc.createElement("b");
  target.appendChild(after);
  const [first, second] = mount(fixture, "<p>First</p><p>Second</p>");
  const newNodes = parseNodes(doc, "<p>First updated</p><p>Second updated</p>");
  let inserts = 0;
  const originalInsertBefore = target.insertBefore.bind(target);
  target.insertBefore = (node, reference) => {
    inserts++;
    return originalInsertBefore(node, reference);
  };

  const result = patchRange({
    target,
    anchors,
    oldNodes: [first, second],
    newNodes,
    patchElement: patchHook(),
    onDiscard: () => assert.fail("no old nodes should be discarded"),
  });

  assert.equal(inserts, 0);
  assert.deepEqual(result, [first, second]);
  assert.deepEqual(target.childNodes, [before, anchors.start, first, second, anchors.end, after]);
  assert.equal(anchors.start.parentNode, target);
  assert.equal(anchors.end.parentNode, target);
});

test("portal-style range patches keep anchors and remove old content without a wrapper", () => {
  const fixture = setup();
  const { doc, target, anchors } = fixture;
  const [spanA, spanB, section] = mount(
    fixture,
    '<span data-ruby-key="a">One</span>' +
      '<span data-ruby-key="b">Two</span>' +
      '<section data-ruby-component="child"><b>Child</b></section>',
  );
  const discarded = [];

  const reordered = patchRange({
    target,
    anchors,
    oldNodes: [spanA, spanB, section],
    newNodes: parseNodes(doc, '<span data-ruby-key="b">Two updated</span><span data-ruby-key="a">One updated</span>'),
    patchElement: patchHook(),
    onDiscard: node => discarded.push(node),
  });

  assert.deepEqual(reordered, [spanB, spanA]);
  assert.deepEqual(discarded, [section]);
  assert.equal(section.parentNode, null);
  assert.equal(spanB.textContent, "Two updated");
  assert.equal(spanA.textContent, "One updated");
  assert.equal(spanB.parentNode, target);
  assert.equal(spanA.parentNode, target);

  const shrunk = patchRange({
    target,
    anchors,
    oldNodes: reordered,
    newNodes: parseNodes(doc, '<span data-ruby-key="a">One updated</span>'),
    patchElement: patchHook(),
    onDiscard: node => discarded.push(node),
  });

  assert.deepEqual(shrunk, [spanA]);
  assert.deepEqual(contentBetween(target, anchors), [spanA]);
  assert.deepEqual(discarded, [section, spanB]);
  assert.equal(spanA.parentNode, target);
  assert.equal(target.firstChild, anchors.start);
  assert.equal(target.childNodes.at(-1), anchors.end);
});
