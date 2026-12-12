# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require_relative '../framework/facet/browser'

class ClientJsTest < Minitest::Test
  def setup
    @js = FacetClientJs.new
    @focus = FacetClientFocus.new
  end

  def test_take_command_returns_empty_string_when_idle_and_drains_queue
    assert_equal '', @js.take_command

    @js.call('console.log', 'hello')
    first = JSON.parse(@js.take_command)
    assert_equal 1, first.length
    assert_equal '', @js.take_command
  end

  def test_call_without_on_result_returns_pipelined_handle
    handle = @js.call('document.querySelector', '#app')

    assert_instance_of FacetClientJsObject, handle
    assert_equal(
      [{ 'op' => 'call', 'path' => 'document.querySelector', 'args' => ['#app'], 'id' => 1 }],
      JSON.parse(@js.take_command)
    )
  end

  def test_call_with_on_result_returns_nil_and_omits_id
    result = @js.call('navigator.clipboard.writeText', 'copied', on_result: :on_copied, on_error: :on_copy_error)

    assert_nil result
    assert_equal(
      [{
        'op' => 'call',
        'path' => 'navigator.clipboard.writeText',
        'args' => ['copied'],
        'on_result' => 'on_copied',
        'on_error' => 'on_copy_error'
      }],
      JSON.parse(@js.take_command)
    )
  end

  def test_import_queues_import_with_handle_or_callbacks
    mod = @js.import('chart.js')
    direct = @js.import('dayjs', on_result: :loaded, on_error: :failed)

    assert_instance_of FacetClientJsObject, mod
    assert_nil direct
    assert_equal(
      [
        { 'op' => 'import', 'path' => 'chart.js', 'id' => 1 },
        { 'op' => 'import', 'path' => 'dayjs', 'on_result' => 'loaded', 'on_error' => 'failed' }
      ],
      JSON.parse(@js.take_command)
    )
  end

  def test_new_queues_constructor_with_handle_or_callbacks
    instance = @js.new('URL', 'https://example.com')
    direct = @js.new('Date', 2026, on_result: :got_date)

    assert_instance_of FacetClientJsObject, instance
    assert_nil direct
    assert_equal(
      [
        { 'op' => 'new', 'path' => 'URL', 'args' => ['https://example.com'], 'id' => 1 },
        { 'op' => 'new', 'path' => 'Date', 'args' => [2026], 'on_result' => 'got_date' }
      ],
      JSON.parse(@js.take_command)
    )
  end

  def test_object_operations_and_pipelined_ids
    mod = @js.import('chart.js')
    chart = mod.new(:Chart, 'ctx', { type: 'bar' })
    title = chart.get(:title)
    res = chart.call(:update, 'none')
    set_res = chart.set(:width, 640, on_result: :resized, on_error: :resize_failed)
    dispose_res = chart.dispose

    assert_instance_of FacetClientJsObject, chart
    assert_instance_of FacetClientJsObject, title
    assert_instance_of FacetClientJsObject, res
    assert_nil set_res
    assert_nil dispose_res

    assert_equal(
      [
        { 'op' => 'import', 'path' => 'chart.js', 'id' => 1 },
        { 'op' => 'new_object', 'target' => 1, 'method' => 'Chart', 'args' => ['ctx', { 'type' => 'bar' }], 'id' => 2 },
        { 'op' => 'get_target', 'target' => { '__facet_js_ref' => 2 }, 'prop' => 'title', 'id' => 3 },
        { 'op' => 'call_target', 'target' => { '__facet_js_ref' => 2 }, 'method' => 'update', 'args' => ['none'], 'id' => 4 },
        { 'op' => 'set_target', 'target' => { '__facet_js_ref' => 2 }, 'prop' => 'width', 'value' => 640, 'on_result' => 'resized', 'on_error' => 'resize_failed' },
        { 'op' => 'dispose', 'target' => 2 }
      ],
      JSON.parse(@js.take_command)
    )
  end

  def test_object_call_new_get_with_on_result_return_nil
    obj = @js.import('lib')

    assert_nil obj.call(:run, 1, on_result: :ran)
    assert_nil obj.new(:Widget, on_result: :built, on_error: :build_err)
    assert_nil obj.get(:version, on_result: :got_ver)

    assert_equal(
      [
        { 'op' => 'import', 'path' => 'lib', 'id' => 1 },
        { 'op' => 'call_target', 'target' => { '__facet_js_ref' => 1 }, 'method' => 'run', 'args' => [1], 'on_result' => 'ran' },
        { 'op' => 'new_object', 'target' => 1, 'method' => 'Widget', 'args' => [], 'on_result' => 'built', 'on_error' => 'build_err' },
        { 'op' => 'get_target', 'target' => { '__facet_js_ref' => 1 }, 'prop' => 'version', 'on_result' => 'got_ver' }
      ],
      JSON.parse(@js.take_command)
    )
  end

  def test_nested_argument_encoding_for_objects_callbacks_and_refs
    obj = @js.import('chart.js')
    ref = FacetClientRef.new(@focus, @js, :canvas)
    cb = @js.callback(:on_point_click)

    assert_equal({ '__facet_js_ref' => 1 }, obj.to_facet_js_arg)
    assert_equal({ '__facet_ref' => 'canvas' }, ref.to_facet_js_arg)
    assert_equal({ '__facet_js_cb' => 'on_point_click' }, cb.to_facet_js_arg)

    @js.call('setupChart', ref, { plugins: [obj], onClick: cb, nested: { target: ref } })
    obj.set(:handler, { callback: cb, list: [ref, obj] })

    assert_equal(
      [
        { 'op' => 'import', 'path' => 'chart.js', 'id' => 1 },
        {
          'op' => 'call',
          'path' => 'setupChart',
          'args' => [
            { '__facet_ref' => 'canvas' },
            {
              'plugins' => [{ '__facet_js_ref' => 1 }],
              'onClick' => { '__facet_js_cb' => 'on_point_click' },
              'nested' => { 'target' => { '__facet_ref' => 'canvas' } }
            }
          ],
          'id' => 2
        },
        {
          'op' => 'set_target',
          'target' => { '__facet_js_ref' => 1 },
          'prop' => 'handler',
          'value' => {
            'callback' => { '__facet_js_cb' => 'on_point_click' },
            'list' => [{ '__facet_ref' => 'canvas' }, { '__facet_js_ref' => 1 }]
          }
        }
      ],
      JSON.parse(@js.take_command)
    )
  end

  def test_client_ref_focus_and_js_interop
    email_ref = FacetClientRef.new(@focus, @js, :email)
    email_ref.focus
    assert_equal 'email', @focus.take_command

    nil_ref = FacetClientRef.new(@focus, @js, nil)
    assert_equal({ '__facet_ref' => '' }, nil_ref.to_facet_js_arg)
    nil_ref.focus
    assert_equal '', @focus.take_command

    ref = FacetClientRef.new(@focus, @js, :input)
    ref.focus
    assert_equal 'input', @focus.take_command

    rect = ref.call(:getBoundingClientRect)
    val = ref.get(:value)
    ref.set(:value, 'updated', on_result: :after_set)
    assert_nil ref.call(:scrollIntoView, { behavior: 'smooth' }, on_result: :scrolled, on_error: :scroll_err)
    assert_nil ref.get(:selectionStart, on_result: :got_start)

    assert_instance_of FacetClientJsObject, rect
    assert_instance_of FacetClientJsObject, val
    assert_equal(
      [
        { 'op' => 'call_target', 'target' => { '__facet_ref' => 'input' }, 'method' => 'getBoundingClientRect', 'args' => [], 'id' => 1 },
        { 'op' => 'get_target', 'target' => { '__facet_ref' => 'input' }, 'prop' => 'value', 'id' => 2 },
        { 'op' => 'set_target', 'target' => { '__facet_ref' => 'input' }, 'prop' => 'value', 'value' => 'updated', 'on_result' => 'after_set' },
        { 'op' => 'call_target', 'target' => { '__facet_ref' => 'input' }, 'method' => 'scrollIntoView', 'args' => [{ 'behavior' => 'smooth' }], 'on_result' => 'scrolled', 'on_error' => 'scroll_err' },
        { 'op' => 'get_target', 'target' => { '__facet_ref' => 'input' }, 'prop' => 'selectionStart', 'on_result' => 'got_start' }
      ],
      JSON.parse(@js.take_command)
    )
  end
end
