export function componentRequest(root, lifetime, deliver) {
  let pendingGet;
  let pendingPost;
  lifetime.addEventListener("abort", () => {
    pendingGet?.abort();
    pendingPost?.abort();
  }, { once: true });

  return async function dispatch(request) {
    const isPost = request?.type === "post";
    if (isPost) {
      if (pendingPost || lifetime.aborted) return;
    } else {
      pendingGet?.abort();
      if (!request || request.type === "cancel" || lifetime.aborted) return;
    }
    const controller = new AbortController();
    if (isPost) pendingPost = controller;
    else pendingGet = controller;
    let status = 0;
    let body = null;
    try {
      const url = new URL(request.url, root.baseURI);
      if (!isPost) for (const [key, value] of Object.entries(request.query)) url.searchParams.set(key, value);
      if (url.origin === root.ownerDocument.location.origin && /^https?:$/.test(url.protocol)) {
        const options = { headers: { Accept: "application/json" }, redirect: "error", signal: controller.signal };
        if (isPost) {
          options.method = "POST";
          options.body = new URLSearchParams(request.fields);
        }
        const response = await fetch(url, options);
        if (response.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase() === "application/json") {
          body = await response.json();
          status = response.status;
        }
      }
    } catch (error) {
      if (!controller.signal.aborted) console.error(error);
    }
    await Promise.resolve();
    if (isPost) {
      if (pendingPost === controller) pendingPost = undefined;
    } else if (pendingGet === controller) pendingGet = undefined;
    if (controller.signal.aborted || !root.isConnected) return;
    deliver(request.handler, status, body);
  };
}

export function componentTurn(render, drain, dispatch) {
  let result;
  let command;
  try {
    result = render();
  } finally {
    command = drain();
  }
  if (command) dispatch(command);
  return result;
}
