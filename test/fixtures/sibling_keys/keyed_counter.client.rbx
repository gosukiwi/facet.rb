class KeyedCounter
  @@mounts = 0

  def initialize(label)
    @label = label
    @count = 0
    @mount = 0
  end

  def mounted
    @@mounts += 1
    @mount = @@mounts
    puts "mounted #{@label} #{@mount}"
  end

  def unmounted
    puts "unmounted #{@label} #{@mount}"
  end

  def increment
    @count += 1
  end

  def render
    <div class="counter" data-counter={@label} data-mount={@mount}>
      <output class="count">{@count}</output>
      <button class="increment" type="button" on_click={:increment}>+</button>
    </div>
  end
end
