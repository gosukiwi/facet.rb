require_relative "lifecycle_child.client.rbx"

class LifecycleParent
  def initialize
    @phase = 0
  end

  def advance
    @phase += 1
  end

  def render
    child = case @phase
    when 0, 4
      plain
    when 1, 2
      LifecycleChild.render(value: 10)
    when 3
      LifecycleChild.render(value: 20)
    when 5
      LifecycleChild.render(value: 30)
    end
    <section>
      <button id="advance" on_click={:advance}>Advance</button>
      <output id="phase">{@phase}</output>
      {child}
    </section>
  end

  def plain
    <button id="child">Plain</button>
  end
end
