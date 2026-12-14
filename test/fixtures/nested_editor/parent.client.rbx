require_relative "child.client.rbx"

class NestedEditorParent
  def initialize
    @renders = 0
    @phase = 0
    @ready = false
    @show_details = true
  end

  def mounted
    @ready = true
  end

  def keep_focus(event)
    event.prevent_default
  end

  def rerender
    @renders += 1
  end

  def advance
    @phase += 1
    @renders += 1
  end

  def toggle_details
    @show_details = !@show_details
  end

  def toolbar(children:)
    <div>{children}</div>
  end

  def render(children:)
    initial = @phase == 0 ? "Initial text" : "Next text"
    <section>
      <button id="rerender" on_mousedown={:keep_focus} on_click={:rerender}>Re-render</button>
      <button id="advance" on_click={:advance}>Advance</button>
      <.Toolbar><button id="toggle-details" on_click={:toggle_details}>Toggle details</button></.Toolbar>
      <output id="ready">{@ready}</output>
      <output id="renders">{@renders}</output>
      <div>{@show_details ? children : nil}</div>
      <NestedEditorChild value={initial} />
    </section>
  end
end
