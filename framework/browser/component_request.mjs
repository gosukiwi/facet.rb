export async function jsonResponse(prepare, signal) {
  try {
    const request = prepare();
    if (!request) return [0, null];
    const response = await fetch(request.url, {
      ...request.options, headers: { Accept: "application/json" }, redirect: "error", signal,
    });
    if (response.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase() === "application/json") {
      return [response.status, await response.json()];
    }
  } catch (error) {
    if (!signal.aborted) console.error(error);
  }
  return [0, null];
}

export function componentRequest(root, lifetime, deliver) {
  const pending = { get: new Map(), post: new Map() };
  lifetime.addEventListener("abort", () => {
    for (const slots of Object.values(pending)) {
      for (const controller of slots.values()) controller.abort();
      slots.clear();
    }
  }, { once: true });

  function prepare(request) {
    const method = request.type === "cancel" ? request.method : request.type;
    const slots = pending[method];
    const slot = request.slot ?? null;
    const current = slots.get(slot);
    if (request.type === "cancel") {
      current?.abort();
      slots.delete(slot);
      return;
    }
    if (lifetime.aborted) return;
    if (method === "post" && current) {
      console.warn(`Component POST skipped for ${slot === null ? "unnamed default slot" : `slot :${slot}`}`);
      return;
    }
    current?.abort();
    const reservation = new AbortController();
    slots.set(slot, reservation);
    return {
      launch: () => launch(request, method, slot, reservation),
      discard: () => {
        if (slots.get(slot) === reservation) {
          slots.delete(slot);
          reservation.abort();
        }
      },
    };
  }

  async function launch(request, method, slot, controller) {
    const slots = pending[method];
    if (controller.signal.aborted || slots.get(slot) !== controller || lifetime.aborted) return;
    const isPost = method === "post";
    const [status, body] = await jsonResponse(() => {
      const url = new URL(request.url, root.baseURI);
      if (!isPost) for (const [key, value] of Object.entries(request.query)) url.searchParams.set(key, value);
      if (url.origin !== root.ownerDocument.location.origin || !/^https?:$/.test(url.protocol)) return;
      const options = isPost ? { method: "POST", body: new URLSearchParams(request.fields) } : {};
      return { url, options };
    }, controller.signal);
    if (slots.get(slot) === controller) slots.delete(slot);
    if (controller.signal.aborted || !root.isConnected) return;
    deliver(request.handler, status, body);
  }

  return prepare;
}

export function launchCommands(commands) {
  for (const command of commands) command.launch().catch(console.error);
}

export function commitRequests(commit, commands) {
  try {
    commit();
  } catch (error) {
    for (const command of commands) command.discard();
    throw error;
  }
  launchCommands(commands);
}
