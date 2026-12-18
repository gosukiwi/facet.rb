import { createRangeNodeKey } from "./dom_keys.mjs";

function nodeNameFor(node) {
  return String(node.nodeName || node.tagName || "").toLowerCase();
}

function compatibleNodes(oldNode, newNode) {
  if (!oldNode || !newNode) return false;
  if (oldNode.nodeType !== newNode.nodeType) return false;
  if (oldNode.nodeType === 1) return nodeNameFor(oldNode) === nodeNameFor(newNode);
  return oldNode.nodeType === 3 || oldNode.nodeType === 8;
}

function removeNode(node) {
  if (node.parentNode) node.parentNode.removeChild(node);
}

function positionNodes(target, anchors, desired) {
  let current = anchors.start.nextSibling;
  for (const node of desired) {
    if (node === current) {
      current = current.nextSibling;
      continue;
    }
    const reference = current && current !== anchors.end ? current : anchors.end;
    target.insertBefore(node, reference);
  }
  while (current && current !== anchors.end) {
    const next = current.nextSibling;
    removeNode(current);
    current = next;
  }
}

export function patchRange({ target, anchors, oldNodes, newNodes, patchElement, onDiscard }) {
  const discard = onDiscard ?? (() => {});
  const oldKeyOf = createRangeNodeKey(oldNodes);
  const newKeyOf = createRangeNodeKey(newNodes);

  const oldByKey = new Map();
  const oldWithoutKey = [];
  for (const node of oldNodes) {
    const token = oldKeyOf(node);
    if (token !== undefined) {
      if (!oldByKey.has(token)) oldByKey.set(token, []);
      oldByKey.get(token).push(node);
    } else {
      oldWithoutKey.push(node);
    }
  }

  const matches = new Map();
  const matchedOld = new Set();
  let unkeyedCursor = 0;
  for (const node of newNodes) {
    const token = newKeyOf(node);
    if (token !== undefined) {
      const candidates = oldByKey.get(token);
      if (!candidates) continue;
      for (let index = 0; index < candidates.length; index++) {
        const candidate = candidates[index];
        if (!compatibleNodes(candidate, node)) continue;
        matches.set(node, candidate);
        matchedOld.add(candidate);
        candidates.splice(index, 1);
        break;
      }
    } else {
      const candidate = oldWithoutKey[unkeyedCursor++];
      if (candidate && !matchedOld.has(candidate) && compatibleNodes(candidate, node)) {
        matches.set(node, candidate);
        matchedOld.add(candidate);
      }
    }
  }

  for (const oldNode of oldNodes) {
    if (matchedOld.has(oldNode)) continue;
    discard(oldNode);
    removeNode(oldNode);
  }

  const desired = [];
  for (const newNode of newNodes) {
    const oldNode = matches.get(newNode);
    if (!oldNode) {
      desired.push(newNode);
      continue;
    }
    if (oldNode.nodeType === 3 || oldNode.nodeType === 8) {
      if (oldNode.nodeValue !== newNode.nodeValue) oldNode.nodeValue = newNode.nodeValue;
      desired.push(oldNode);
      continue;
    }
    const patched = patchElement ? patchElement(oldNode, newNode) : newNode;
    if (patched && patched !== oldNode) {
      discard(oldNode);
      removeNode(oldNode);
      desired.push(patched);
    } else {
      desired.push(oldNode);
    }
  }

  positionNodes(target, anchors, desired);
  return desired;
}
