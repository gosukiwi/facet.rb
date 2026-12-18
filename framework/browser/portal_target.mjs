export function describePortalTarget(kind, target) {
  if (kind === "body") return "document.body";
  return `${kind} ${JSON.stringify(target ?? "")}`;
}

export function resolvePortalTarget(doc, kind, target) {
  if (!doc) throw new Error("Portal requires a document");
  switch (kind) {
    case "body":
      return doc.body ?? null;
    case "selector": {
      if (typeof target !== "string" || target.trim() === "") {
        throw new Error(`Invalid Portal selector ${JSON.stringify(target ?? "")}: selector must be a non-empty string`);
      }
      try {
        return doc.querySelector(target) ?? null;
      } catch (error) {
        throw new Error(`Invalid Portal selector ${JSON.stringify(target)}: ${error?.message ?? String(error)}`);
      }
    }
    case "id": {
      if (typeof target !== "string" || target === "") {
        throw new Error(`Invalid Portal id target ${JSON.stringify(target ?? "")}: id must be a non-empty string`);
      }
      return doc.getElementById(target) ?? null;
    }
    default:
      throw new Error(`Invalid Portal target kind ${JSON.stringify(kind ?? "")}`);
  }
}
