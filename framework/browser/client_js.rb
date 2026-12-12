# frozen_string_literal: true

require 'json'

# Queues browser JavaScript interop commands owned by a mounted component.
class FacetClientJs
  def initialize
    @commands = []
    @next_id = 0
  end

  def call(path, *args, on_result: nil, on_error: nil)
    enqueue(
      { 'op' => 'call', 'path' => path.to_s, 'args' => encode_args(args) },
      on_result: on_result,
      on_error: on_error
    )
  end

  def import(specifier, on_result: nil, on_error: nil)
    enqueue(
      { 'op' => 'import', 'path' => specifier.to_s },
      on_result: on_result,
      on_error: on_error
    )
  end

  def new(path, *args, on_result: nil, on_error: nil)
    enqueue(
      { 'op' => 'new', 'path' => path.to_s, 'args' => encode_args(args) },
      on_result: on_result,
      on_error: on_error
    )
  end

  def callback(handler)
    FacetClientJsCallback.new(handler)
  end

  def take_command
    commands = @commands
    @commands = []
    commands.empty? ? +'' : "[#{commands.join(',')}]"
  end

  def enqueue_object_op(operation, target_id, fields = {}, **options)
    enqueue({ 'op' => operation, 'target' => target_id }.merge(fields), **options)
  end

  def enqueue_ref_op(operation, ref_name, fields = {}, **options)
    enqueue({ 'op' => operation, 'ref' => ref_name }.merge(fields), **options)
  end

  def encode_args(args)
    args.map { |arg| encode_arg(arg) }
  end

  def encode_arg(value)
    case value
    when Hash
      value.transform_values { |item| encode_arg(item) }
    when Array
      value.map { |item| encode_arg(item) }
    else
      value.respond_to?(:to_facet_js_arg) ? value.to_facet_js_arg : value
    end
  end

  private

  def enqueue(command, on_result: nil, on_error: nil, allocate_handle: true)
    command['on_result'] = on_result.to_s unless on_result.nil?
    command['on_error'] = on_error.to_s unless on_error.nil?

    handle = nil
    if allocate_handle && on_result.nil?
      @next_id += 1
      command['id'] = @next_id
      handle = FacetClientJsObject.new(self, @next_id)
    end

    @commands << JSON.generate(command)
    handle
  end
end

# Handle to a JavaScript object or pipelined result in a mounted component.
class FacetClientJsObject
  def initialize(client_js, object_id)
    @js = client_js
    @id = object_id
  end

  def call(method, *args, on_result: nil, on_error: nil)
    @js.enqueue_object_op(
      'call_object',
      @id,
      { 'method' => method.to_s, 'args' => @js.encode_args(args) },
      on_result: on_result,
      on_error: on_error
    )
  end

  def new(method, *args, on_result: nil, on_error: nil)
    @js.enqueue_object_op(
      'new_object',
      @id,
      { 'method' => method.to_s, 'args' => @js.encode_args(args) },
      on_result: on_result,
      on_error: on_error
    )
  end

  def get(prop, on_result: nil, on_error: nil)
    @js.enqueue_object_op(
      'get_object',
      @id,
      { 'prop' => prop.to_s },
      on_result: on_result,
      on_error: on_error
    )
  end

  def set(prop, value, on_result: nil, on_error: nil)
    @js.enqueue_object_op(
      'set_object',
      @id,
      { 'prop' => prop.to_s, 'value' => @js.encode_arg(value) },
      on_result: on_result,
      on_error: on_error,
      allocate_handle: false
    )
  end

  def dispose
    @js.enqueue_object_op('dispose', @id, allocate_handle: false)
  end

  def to_facet_js_arg
    { '__facet_js_ref' => @id }
  end
end

# Reference to a Ruby component method passed as a JavaScript callback.
class FacetClientJsCallback
  def initialize(handler)
    @handler = handler.to_s
  end

  def to_facet_js_arg
    { '__facet_js_cb' => @handler }
  end
end
