class NestedEditorPanel
  def initialize
    @count = 0
    @changed_visibility = false
    @ready = false
  end

  def mounted
    @ready = true
  end

  def rerender
    @count += 1
  end

  def toggle
    @changed_visibility = !@changed_visibility
  end

  def render(children:, name:, initially_hidden: false)
    <section data-panel={name} data-ready={@ready}>
      <button class="rerender" on_click={:rerender}>Re-render {name}</button>
      <button class="toggle" on_click={:toggle}>Toggle {name}</button>
      <output>{@count}</output>
      <div class="content">{children if @changed_visibility == initially_hidden}</div>
    </section>
  end
end
