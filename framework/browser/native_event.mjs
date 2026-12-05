export function dispatchNativeEvent(event, isReady, deliver, ready) {
  if (isReady) {
    deliver(event);
  } else {
    ready.then(state => { if (state) deliver(null); }).catch(console.error);
  }
}

export function effectQueue(isActive) {
  const effects = [];
  let scheduled = false;
  return effect => {
    effects.push(effect);
    if (scheduled) return;
    scheduled = true;
    // Safari may run microtasks before a trusted event's native submit action.
    setTimeout(() => {
      try {
        while (effects.length) {
          const next = effects.shift();
          if (isActive()) {
            try { next(); } catch (error) { console.error(error); }
          }
        }
      } finally {
        scheduled = false;
      }
    }, 0);
  };
}

export function scheduleTurn({ update, event, takeFocus, drainCommands, enqueue, apply, prepare }) {
  let result;
  let focus;
  let commands;
  try {
    result = update();
    if (event && result.prevent_default && event.cancelable) event.preventDefault();
  } finally {
    focus = takeFocus();
    commands = drainCommands();
  }
  commands = prepare(commands);
  enqueue(() => apply(result, focus, commands));
}
