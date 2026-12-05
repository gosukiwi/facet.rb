export function commitNativeEvent(event, update, commit) {
  const result = update();
  if (event && result.prevent_default && event.cancelable) event.preventDefault();
  commit(result.markup);
}

export function dispatchNativeEvent(event, isReady, deliver, ready) {
  if (isReady) {
    deliver(event);
  } else {
    ready.then(state => { if (state) deliver(null); }).catch(console.error);
  }
}
