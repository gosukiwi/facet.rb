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
  let pendingGet;
  let pendingPost;
  lifetime.addEventListener("abort", () => {
    pendingGet?.abort();
    pendingPost?.abort();
  }, { once: true });

  function prepare(request) {
    const isPost = request.type === "post";
    if (isPost && (pendingPost || lifetime.aborted)) return async () => {};
    let reservation;
    if (!isPost) {
      pendingGet?.abort();
      pendingGet = undefined;
      if (request.type !== "cancel" && !lifetime.aborted) {
        reservation = new AbortController();
        pendingGet = reservation;
      }
    }
    return () => launch(request, isPost, reservation);
  }

  async function launch(request, isPost, reservation) {
    if (isPost) {
      if (pendingPost || lifetime.aborted) return;
    } else if (!reservation || reservation.signal.aborted || pendingGet !== reservation || lifetime.aborted) return;
    const controller = isPost ? new AbortController() : reservation;
    if (isPost) pendingPost = controller;
    const [status, body] = await jsonResponse(() => {
      const url = new URL(request.url, root.baseURI);
      if (!isPost) for (const [key, value] of Object.entries(request.query)) url.searchParams.set(key, value);
      if (url.origin !== root.ownerDocument.location.origin || !/^https?:$/.test(url.protocol)) return;
      const options = isPost ? { method: "POST", body: new URLSearchParams(request.fields) } : {};
      return { url, options };
    }, controller.signal);
    if (isPost) {
      if (pendingPost === controller) pendingPost = undefined;
    } else if (pendingGet === controller) pendingGet = undefined;
    if (controller.signal.aborted || !root.isConnected) return;
    deliver(request.handler, status, body);
  }

  function dispatch(request) { return prepare(request)(); }
  dispatch.prepare = prepare;
  return dispatch;
}
