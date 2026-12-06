# frozen_string_literal: true

# Tracks the focus requested during a browser component update.
class FacetClientFocus
  def initialize
    @command = +''
  end

  def queue(name)
    @command = name
  end

  def take_command
    command = @command
    @command = +''
    command
  end
end

# Identifies a named element in a mounted browser component.
class FacetClientRef
  def initialize(focus, name)
    @focus = focus
    @name = name.to_s
  end

  def focus
    @focus.queue(@name)
  end
end
