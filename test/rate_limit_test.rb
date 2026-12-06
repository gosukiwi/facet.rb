require 'minitest/autorun'
require_relative '../framework/facet'
require_relative '../framework/facet/rate_limit'

class RateLimitTest < Minitest::Test
  def test_policy_consumes_and_serializes_a_denial
    calls = []
    store = Object.new
    store.define_singleton_method(:consume) { |*args| calls << args; calls.length == 1 ? nil : 12 }
    alice = Request.new('', '', nil, nil, rate_limit_store: store, params: { 'account' => 'alice' })
    bob = Request.new('', '', nil, nil, rate_limit_store: store, params: { 'account' => 'bob' })
    policy = Facet::RateLimit.new('login', limit: 3, window: 60, key: ->(request) { request.params.fetch('account') })
    assert_nil policy.call(alice)
    response = policy.call(bob)
    assert_equal [['login', 'alice', 3, 60], ['login', 'bob', 3, 60]], calls
    assert_equal 'text/plain; charset=utf-8', response.type
    assert_equal 'Too many requests', response.body
    socket = StringIO.new
    HTTP.write_response(socket, Response.copy(response))
    assert_includes socket.string, "HTTP/1.1 429 Too Many Requests\r\n"
    assert_includes socket.string, "Retry-After: 12\r\n"
    assert_includes socket.string, "Cache-Control: no-store\r\n"
  end
  def test_validation_missing_store_and_store_errors
    [nil, '', :login].each do |name|
      assert_raises(ArgumentError) { Facet::RateLimit.new(name, limit: 1, window: 1, key: ->(_) {}) }
    end
    [0, -1, 1.5].each do |value|
      assert_raises(ArgumentError) { Facet::RateLimit.new('x', limit: value, window: 1, key: ->(_) {}) }
      assert_raises(ArgumentError) { Facet::RateLimit.new('x', limit: 1, window: value, key: ->(_) {}) }
    end
    assert_raises(ArgumentError) { Facet::RateLimit.new('x', limit: 1, window: 1, key: nil) }
    policy = Facet::RateLimit.new('x', limit: 1, window: 1, key: ->(_) { 'key' })
    error = assert_raises(RuntimeError) { policy.call(Request.new('')) }
    assert_includes error.message, 'rate_limit_store:'
    store = Object.new
    store.define_singleton_method(:consume) { |*| raise 'store failed' }
    error = assert_raises(RuntimeError) { policy.call(Request.new('', rate_limit_store: store)) }
    assert_equal 'store failed', error.message
  end

  def test_slot_uses_same_services_and_workers_do_not_build_store
    seen = []
    app = Facet::Application.new(operations: ->(services) { seen << services; :operations },
      rate_limit_store: ->(services) { seen << services; :store })
    app.operations('build', [])
    assert_equal 1, seen.length
    slot = app.handler_slot('build', [])
    assert_same seen[1], seen[2]
    assert_equal :store, slot.rate_limit_store
  end
end
