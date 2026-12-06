require_relative 'support/route_fixture'

class RouteMiddlewareTest < Minitest::Test
  include RouteFixture

  def test_inheritance_order_skip_and_early_response
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = { middleware: { first: :all, blocked: :post }, cache_control: 'private' }
        def self.first(request)
          request.params['trace'] = 'first'
          nil
        end
        def self.blocked(request)
          Response.text(request.params.fetch('trace', 'blocked'), 403)
        end
      end
    RUBY
    write('app/child/route.rb', <<~RUBY)
      module ChildRoute
        SETTINGS = { skip_middleware: [:first], middleware: { last: :all } }
        def self.last(request)
          request.params['trace'] = 'last'
          nil
        end
        def self.post(request)
          Response.text(request.params['trace'])
        end
      end
    RUBY
    build!
    assert_equal [403, 'text/plain; charset=utf-8', 'blocked', '', '', 'private'], dispatch('POST', '/child')
  end
  def test_rate_limit_store_reaches_middleware_and_response_headers
    write('application.rb', <<~RUBY)
      require 'facet/rate_limit'
      class Store
        def consume(name, key, limit, window)
          raise 'wrong arguments' unless [name, key, limit, window] == ['login', 'alice', 2, 60]
          9
        end
      end
      Application = Facet::Application.new(operations: ->(_) { nil }, rate_limit_store: ->(_) { Store.new })
    RUBY
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = { middleware: { check: :all }, cache_control: 'public' }
        POLICY = Facet::RateLimit.new('login', limit: 2, window: 60, key: ->(_) { 'alice' })
        def self.check(request); POLICY.call(request); end
        def self.get(request); raise 'handler ran'; end
      end
    RUBY
    build!
    head = dispatch('GET', '/', serialize: true)
    assert_includes head, "HTTP/1.1 429 Too Many Requests\r\n"
    assert_includes head, "Retry-After: 9\r\n"
    assert_includes head, "Cache-Control: no-store\r\n"
  end

  def test_invalid_settings_are_rejected_even_without_endpoints
    write('app/route.rb', "module RootRoute\n  SETTINGS = { middleware: { check: :all } }\n  def self.check(request); nil; end\nend\n")
    write('app/child/route.rb', "module ChildRoute\n  SETTINGS = { middleware: { check: :get } }\n  def self.check(request); nil; end\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, 'app/child/route.rb'
    assert_includes output, 'duplicate middleware'
    write('app/child/route.rb', "module ChildRoute\n  SETTINGS = { skip_middleware: [:missing] }\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, 'unknown inherited middleware'
    write('app/child/route.rb', "module ChildRoute\n  SETTINGS = { middleware: { absent: :get } }\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, 'missing public middleware method'
    write('app/child/route.rb', "module ChildRoute\n  SETTINGS = { middleware: { hidden: :get } }\n  def self.hidden(request); nil; end\n  private_class_method :hidden\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, 'middleware method'
  end

  def test_readdition_and_method_selection
    write('app/route.rb', "module RootRoute\n  SETTINGS = { middleware: { check: :post } }\n  def self.check(request); Response.text('root', 403); end\nend\n")
    write('app/child/route.rb', "module ChildRoute\n  SETTINGS = { skip_middleware: [:check], middleware: { check: :get } }\n  def self.check(request); Response.text('child', 401).no_store; end\n  def self.post(request); Response.text('posted'); end\nend\n")
    page('app/child/page.rbx', 'ChildPage', '<p>page</p>')
    build!
    assert_equal [401, 'child', 'no-store'], dispatch('GET', '/child').values_at(0, 2, 5)
    assert_equal [200, 'posted'], dispatch('POST', '/child').values_at(0, 2)
    assert_equal 404, dispatch('GET', '/missing')[0]
  end
  def test_method_must_accept_request_and_public_reexport_is_allowed
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n def self.check; end\nend\n")
    output, status = build
    refute status.success?, output
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n private_class_method def self.check(request); nil; end\n public_class_method :check\nend\n")
    build!
  end
  def test_order_and_sibling_isolation
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {first: :all}}\n def self.first(request); request.params['trace'] = 'a'; nil; end\nend\n")
    write('app/child/route.rb', "module ChildRoute\n SETTINGS = {middleware: {second: :all}}\n def self.second(request); request.params['trace'] += 'b'; nil; end\n def self.get(request); Response.text(request.params['trace']); end\nend\n")
    write('app/sibling/route.rb', "module SiblingRoute\n SETTINGS = {skip_middleware: [:first]}\n def self.get(request); Response.text(request.params.fetch('trace', 'none')); end\nend\n")
    build!
    assert_equal 'ab', dispatch('GET', '/child')[2]
    assert_equal 'none', dispatch('GET', '/sibling')[2]
  end

  def test_invalid_selector_rejected
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {check: :head}}\n def self.check(request); nil; end\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, 'app/route.rb'
  end
  def test_early_response_commits_session
    write('application.rb', "class Store\n def replace(_old, _new, data, _expiry); raise 'missing value' unless data['key'] == 'value'; end\nend\nApplication = Facet::Application.new(operations: ->(_) { nil }, session: ->(_) { Facet::SessionConfig.new(Store.new, 300) })\n")
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n def self.check(request); request.session['key'] = 'value'; Response.text('stopped', 403); end\n def self.get(request); raise 'handler ran'; end\nend\n")
    build!
    response = dispatch('GET', '/')
    assert_equal [403, 'stopped'], response.values_at(0, 2)
    assert_match(/\Asession=[0-9a-f]{64};/, response[4])
  end

  def test_invalid_middleware_return_raises_request_error
    write('app/route.rb', "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n def self.check(request); false; end\n def self.get(request); Response.text('handler'); end\nend\n")
    build!
    env = {'ROUTE_REQUEST' => JSON.generate(['GET', '/', {}, '', ''])}
    output, status = Open3.capture2e(env, RbConfig.ruby, '-I', RouteFixture::FRAMEWORK, '-e', RouteFixture::DISPATCH, File.join(@root, 'build/server.rb'))
    refute status.success?
    assert_includes output, 'invalid middleware response'
  end
  def test_string_named_visibility_changes
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = {middleware: {check: :all}}
        def self.check(request); nil; end
        private_class_method "check"
      end
    RUBY
    output, status = build
    refute status.success?
    assert_includes output, 'missing public middleware method'
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = {middleware: {check: :all}}
        def self.check(request); nil; end
        private_class_method "check"
        public_class_method "check"
      end
    RUBY
    build!
  end
  def test_explicit_self_visibility_changes
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = {middleware: {check: :all}}
        def self.check(request); nil; end
        self.private_class_method :check
      end
    RUBY
    output, status = build
    refute status.success?
    assert_includes output, 'missing public middleware method'
    write('app/route.rb', <<~RUBY)
      module RootRoute
        SETTINGS = {middleware: {check: :all}}
        def self.check(request); nil; end
        self.private_class_method :check
        self.public_class_method :check
      end
    RUBY
    build!
  end
  def test_literal_visibility_lists_and_reexports
    ['[:check]', '%i[check]', '*[:check]'].each do |names|
      source = "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n def self.check(request); nil; end\n private_class_method #{names}\n"
      write('app/route.rb', source + "end\n")
      output, status = build
      refute status.success?, names
      assert_includes output, 'missing public middleware method'
      write('app/route.rb', source + " public_class_method #{names}\nend\n")
      build!
    end
  end

  def test_singleton_class_visibility_changes
    %w[private protected].each do |visibility|
      source = "module RootRoute\n SETTINGS = {middleware: {check: :all}}\n def self.check(request); nil; end\n class << self\n #{visibility} :check\n"
      write('app/route.rb', source + " end\nend\n")
      output, status = build
      refute status.success?, visibility
      assert_includes output, 'missing public middleware method'
      write('app/route.rb', source + " public :check\n end\nend\n")
      build!
    end
  end
end
