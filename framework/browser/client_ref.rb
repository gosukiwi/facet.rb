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
  UNSET = Object.new.freeze
  private_constant :UNSET

  def initialize(focus, client_js_or_name, name = UNSET)
    @focus = focus
    if name.equal?(UNSET)
      @js = nil
      @name = client_js_or_name.to_s
    else
      @js = client_js_or_name
      @name = name.to_s
    end
  end

  def focus
    @focus.queue(@name)
  end

  def call(method, *args, on_result: nil, on_error: nil)
    @js.enqueue_ref_op(
      'call_ref',
      @name,
      { 'method' => method.to_s, 'args' => @js.encode_args(args) },
      on_result: on_result,
      on_error: on_error
    )
  end

  def get(prop, on_result: nil, on_error: nil)
    @js.enqueue_ref_op(
      'get_ref',
      @name,
      { 'prop' => prop.to_s },
      on_result: on_result,
      on_error: on_error
    )
  end

  def set(prop, value, on_result: nil, on_error: nil)
    @js.enqueue_ref_op(
      'set_ref',
      @name,
      { 'prop' => prop.to_s, 'value' => @js.encode_arg(value) },
      on_result: on_result,
      on_error: on_error,
      allocate_handle: false
    )
  end

  def to_facet_js_arg
    { '__facet_ref' => @name }
  end
end
