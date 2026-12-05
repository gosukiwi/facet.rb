class FacetClientFocus
  def initialize
    @command = ""
  end

  def queue(name)
    @command = name
  end

  def take_command
    command = @command
    @command = ""
    command
  end
end

class FacetClientRef
  def initialize(focus, name)
    @focus = focus
    @name = name.to_s
  end

  def focus
    @focus.queue(@name)
  end
end
