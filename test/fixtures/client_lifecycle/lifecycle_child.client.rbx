class LifecycleChild
  def initialize(value)
    @count = value
  end

  def mounted
    @count += 1
    puts "mounted #{@count}"
  end

  def unmounted
    puts "unmounted #{@count}"
  end

  def increment
    @count += 1
  end

  def render
    <button id="child" on_click={:increment}>{@count}</button>
  end
end
