Build this app with the pinned toolchain, then run its `build/server` on a local port.
Submit an empty form twice: the conditional error input receives focus each time,
even on the second unchanged render. A nonempty title returns a successful response.
The form root button focuses the form. Before rerender, the missing and duplicate
buttons do not move focus; rerender makes each target unique and present without
replaying either request. Afterwards those buttons focus their respective inputs.
Repeat in the other forms to check instance isolation. The frame button focuses its
own title even though the nested form has similarly named controls.

To check a late response, enter `delay` in the nested form, submit it, then click
“Toggle nested form” before the five-second response finishes. Toggle it back
on after the response; the fresh form must not display or focus an error.
