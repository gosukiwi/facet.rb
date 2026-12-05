export function dispatchNativeEvent(event, isReady, deliver, ready) {
  if (isReady) {
    deliver(result => {
      if (result.prevent_default && event.cancelable) event.preventDefault();
    });
  } else {
    ready.then(state => { if (state) deliver(() => {}); }).catch(console.error);
  }
}
