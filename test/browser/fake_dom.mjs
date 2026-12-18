class FakeNode {
  constructor(ownerDocument) {
    this.ownerDocument = ownerDocument;
    this.parentNode = null;
    this.childNodes = [];
  }

  get parentElement() {
    return this.parentNode?.nodeType === 1 ? this.parentNode : null;
  }

  get isConnected() {
    for (let current = this; current; current = current.parentNode) {
      if (current === this.ownerDocument) return true;
    }
    return false;
  }

  get firstChild() {
    return this.childNodes[0] ?? null;
  }

  get nextSibling() {
    if (!this.parentNode) return null;
    const index = this.parentNode.childNodes.indexOf(this);
    return index === -1 ? null : this.parentNode.childNodes[index + 1] ?? null;
  }

  get previousSibling() {
    if (!this.parentNode) return null;
    const index = this.parentNode.childNodes.indexOf(this);
    return index <= 0 ? null : this.parentNode.childNodes[index - 1];
  }

  appendChild(node) {
    return this.insertBefore(node, null);
  }

  insertBefore(node, reference) {
    if (node.parentNode) node.parentNode.removeChild(node);
    const index = reference ? this.childNodes.indexOf(reference) : this.childNodes.length;
    if (index === -1) throw new Error("Reference node is not a child");
    node.parentNode = this;
    this.childNodes.splice(index, 0, node);
    return node;
  }

  removeChild(node) {
    const index = this.childNodes.indexOf(node);
    if (index === -1) throw new Error("Node is not a child");
    this.childNodes.splice(index, 1);
    node.parentNode = null;
    return node;
  }

  remove() {
    this.parentNode?.removeChild(this);
  }
}

class FakeCharacterData extends FakeNode {
  constructor(ownerDocument, nodeType, value) {
    super(ownerDocument);
    this.nodeType = nodeType;
    this.nodeValue = value;
  }

  get data() {
    return this.nodeValue;
  }

  set data(value) {
    this.nodeValue = value;
  }

  get textContent() {
    return this.nodeValue;
  }

  set textContent(value) {
    this.nodeValue = String(value);
  }
}

function parseAttributes(source) {
  const attributes = new Map();
  const pattern = /\s+([a-zA-Z0-9:_-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
  let match;
  while ((match = pattern.exec(source))) {
    const value = match[2] ?? match[3] ?? match[4] ?? "";
    attributes.set(match[1], value);
  }
  return attributes;
}

function decodeText(text) {
  return text
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&quot;", '"')
    .replaceAll("&#39;", "'")
    .replaceAll("&amp;", "&");
}

export function parseHtml(doc, markup) {
  const fragment = doc.createDocumentFragment();
  const stack = [fragment];
  const pattern = /<!--([\s\S]*?)-->|<(\/?)([a-zA-Z0-9-]+)((?:\s+[a-zA-Z0-9:_-]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))?)*)\s*(\/?)>|([^<]+)/g;
  let match;
  while ((match = pattern.exec(markup))) {
    if (match[1] !== undefined) {
      stack.at(-1).appendChild(doc.createComment(match[1]));
      continue;
    }
    if (match[6] !== undefined) {
      stack.at(-1).appendChild(doc.createTextNode(decodeText(match[6])));
      continue;
    }
    const [, , closing, tag, attributeSource, selfClosing] = match;
    if (closing) {
      if (stack.length > 1) stack.pop();
      continue;
    }
    const element = doc.createElement(tag);
    for (const [name, value] of parseAttributes(attributeSource)) {
      element.setAttribute(name, value);
    }
    stack.at(-1).appendChild(element);
    if (!selfClosing) stack.push(element);
  }
  return fragment;
}

function matchesSimple(element, selector) {
  let remainder = selector.trim();
  if (!remainder) return false;
  const tagMatch = remainder.match(/^[a-zA-Z][a-zA-Z0-9-]*/);
  if (tagMatch) {
    if (element.tagName !== tagMatch[0].toUpperCase()) return false;
    remainder = remainder.slice(tagMatch[0].length);
  }
  const tokenPattern = /^([.#])([a-zA-Z0-9_-]+)|^\[([a-zA-Z0-9:_-]+)(?:=(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\]/;
  while (remainder) {
    const token = remainder.match(tokenPattern);
    if (!token) return false;
    remainder = remainder.slice(token[0].length);
    if (token[1] === ".") {
      const classes = (element.getAttribute("class") ?? "").split(/\s+/);
      if (!classes.includes(token[2])) return false;
    } else if (token[1] === "#") {
      if (element.getAttribute("id") !== token[2]) return false;
    } else {
      const name = token[3];
      if (!element.hasAttribute(name)) return false;
      const expected = token[4] ?? token[5] ?? token[6];
      if (expected !== undefined && element.getAttribute(name) !== expected) return false;
    }
  }
  return true;
}

export class FakeElement extends FakeNode {
  constructor(ownerDocument, tag) {
    super(ownerDocument);
    this.nodeType = 1;
    this.tagName = tag.toUpperCase();
    this.nodeName = this.tagName;
    this.attributes = new Map();
  }

  get children() {
    return this.childNodes.filter(child => child.nodeType === 1);
  }

  getAttribute(name) {
    return this.attributes.has(name) ? this.attributes.get(name) : null;
  }

  hasAttribute(name) {
    return this.attributes.has(name);
  }

  setAttribute(name, value) {
    this.attributes.set(name, String(value));
  }

  removeAttribute(name) {
    this.attributes.delete(name);
  }

  matches(selector) {
    return selector.split(",").some(part => matchesSimple(this, part));
  }

  contains(node) {
    for (let current = node; current; current = current.parentNode) {
      if (current === this) return true;
    }
    return false;
  }

  closest(selector) {
    for (let current = this; current; current = current.parentElement) {
      if (current.matches(selector)) return current;
    }
    return null;
  }

  querySelectorAll(selector) {
    const results = [];
    const visit = node => {
      for (const child of node.childNodes) {
        if (child.nodeType === 1) {
          if (child.matches(selector)) results.push(child);
          visit(child);
        }
      }
    };
    visit(this);
    return results;
  }

  querySelector(selector) {
    const queue = [...this.childNodes];
    while (queue.length) {
      const node = queue.shift();
      if (node.nodeType === 1) {
        if (node.matches(selector)) return node;
        queue.push(...node.childNodes);
      }
    }
    return null;
  }

  get textContent() {
    return this.childNodes.map(child => child.textContent).join("");
  }

  set textContent(value) {
    for (const child of [...this.childNodes]) this.removeChild(child);
    if (value) this.appendChild(this.ownerDocument.createTextNode(String(value)));
  }
}

export class FakeDocument extends FakeNode {
  constructor() {
    super(null);
    this.ownerDocument = this;
    this.nodeType = 9;
    this.documentElement = this.createElement("html");
    this.body = this.createElement("body");
    this.documentElement.appendChild(this.body);
    this.appendChild(this.documentElement);
  }

  appendChild(node) {
    return super.appendChild(node);
  }

  contains(node) {
    for (let current = node; current; current = current.parentNode) {
      if (current === this) return true;
    }
    return false;
  }

  get isConnected() {
    return true;
  }

  createElement(tag) {
    return new FakeElement(this, tag);
  }

  createTextNode(value) {
    return new FakeCharacterData(this, 3, String(value));
  }

  createComment(value) {
    return new FakeCharacterData(this, 8, String(value));
  }

  createDocumentFragment() {
    const fragment = new FakeNode(this);
    fragment.nodeType = 11;
    return fragment;
  }

  createRange() {
    const document = this;
    let context = null;
    return {
      selectNodeContents(node) {
        context = node;
      },
      createContextualFragment(markup) {
        if (!context) throw new Error("No range context");
        return parseHtml(document, markup);
      },
    };
  }

  querySelectorAll(selector) {
    return this.documentElement.querySelectorAll(selector);
  }

  querySelector(selector) {
    if ((selector.match(/\[/g)?.length ?? 0) !== (selector.match(/\]/g)?.length ?? 0)) {
      throw new Error("SyntaxError: malformed selector");
    }
    if (this.documentElement.matches(selector)) return this.documentElement;
    return this.documentElement.querySelector(selector);
  }

  getElementById(id) {
    for (const element of this.querySelectorAll("[id]")) {
      if (element.getAttribute("id") === id) return element;
    }
    return null;
  }
}
