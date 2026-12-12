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
  include FacetClientJsTarget

  def initialize(focus, client_js, name)
    @focus = focus
    @js = client_js
    @name = name.to_s
  end

  def focus
    @focus.queue(@name)
  end

  def to_facet_js_arg
    { '__facet_ref' => @name }
  end
end
