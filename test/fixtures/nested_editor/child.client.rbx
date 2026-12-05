class NestedEditorChild
  @@mounts = 0

  def initialize(value)
    @text = value
    @mount = 0
  end

  def mounted
    @@mounts += 1
    @mount = @@mounts
  end

  def edit(event)
    @text = event.value
  end

  def render
    <div>
      <input id="editor" value={@text} on_input={:edit} />
      <output id="text">{@text}</output>
      <output id="mount">{@mount}</output>
    </div>
  end
end
