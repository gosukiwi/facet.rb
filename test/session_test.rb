require 'minitest/autorun'
require_relative '../framework/facet'

class SessionTest < Minitest::Test
  class Store
    attr_reader :records, :writes, :loads
    def initialize
      @records = {}
      @writes = 0
      @loads = 0
    end
    def load(digest)
      @loads += 1
      record = @records[digest]
      record && Marshal.load(Marshal.dump(record))
    end
    def replace(old_digest, new_digest, data, expires_at)
      @writes += 1
      @records.delete(old_digest) if old_digest
      @records[new_digest] = { 'data' => data, 'expires_at' => expires_at }
    end
    def update_if_active(digest, changes, now)
      @writes += 1
      record = @records[digest]
      return unless record && record['expires_at'] > now
      changes.each { |key, change| change[0] ? record['data'][key] = change[1] : record['data'].delete(key) }
    end
    def delete_value_if_active(digest, key, expected, now)
      record = @records[digest]
      return false unless record && record['expires_at'] > now && record['data'][key] == expected
      record['data'].delete(key)
      true
    end
    def delete(digest)
      @writes += 1
      @records.delete(digest)
    end
  end

  def test_mounted_redirect_flash_uses_dispatch_path_for_native_and_enhanced_forms
    Facet::BasePath.configure('/my-app')
    [false, true].each do |enhanced|
      config = Facet::SessionConfig.new(Store.new, 60)
      request = Request.new(enhanced ? 'application/json' : '', '', config, method: 'POST')
      request.flash[:notice] = 'hello'
      response = request.commit_session(Facet::FormResponse.redirect(request, '/my-app/posts/../one?q=1'))
      cookie = response.session_cookie.split(';').first
      assert_equal 'hello', flash_response(config, cookie, '/one').body
      assert_equal 'absent', flash_response(config, cookie, '/one').body
    end
  ensure
    Facet::BasePath.configure('/')
  end

  def test_mounted_flash_rejects_destinations_outside_mount
    Facet::BasePath.configure('/my-app')
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/my-app/one', 'original')
    queue_flash(config, '/my-app/../one', 'replacement', cookie: cookie)
    assert_equal 'original', flash_response(config, cookie, '/one').body
  ensure
    Facet::BasePath.configure('/')
  end

  def test_flash_supports_named_values_and_hash_reads_in_the_render
    config = Facet::SessionConfig.new(Store.new, 60)
    first = Request.new('', '', config, method: 'POST')
    first.flash[:notice] = 'Draft created.'
    first.flash['nil'] = nil
    first.flash[:false] = false
    assert_nil first.flash[:notice]
    redirect = Facet::FormResponse.redirect(first, '/posts/1?tab=draft#title')
    cookie = first.commit_session(redirect).session_cookie.split(';').first
    request = Request.new('', cookie, config, method: 'GET', path: '/posts/1')
    assert_nil request.flash[:notice]

    response = request.render do
      assert_equal 'Draft created.', request.flash[:notice]
      assert_equal 'Draft created.', request.flash.fetch('notice')
      assert_nil request.flash.fetch(:nil, 'default')
      assert_equal false, request.flash.fetch(:false) { flunk 'A stored value skips the fallback block' }
      assert_nil request.flash[:unknown]
      assert_raises(KeyError) { request.flash.fetch(:unknown) }
      assert_equal 'default', request.flash.fetch(:unknown, 'default')
      assert_equal :unknown, request.flash.fetch(:unknown, 'default') { |key| key }
      Response.text('presentation')
    end
    assert_equal 'presentation', request.commit_session(response).body
    assert_equal 'absent', flash_response(config, cookie, '/posts/1').body
  end

  def test_reading_a_present_false_or_nil_claims_flash
    config = Facet::SessionConfig.new(Store.new, 60)
    [false, nil].each do |value|
      cookie = queue_flash(config, '/one', value)
      first = Request.new('', cookie, config, method: 'GET', path: '/one')
      response = first.render do
        assert_equal [value], [first.flash.fetch(:notice, 'absent')]
        Response.text('rendered')
      end
      first.commit_session(response)
      assert_equal 'absent', flash_response(config, cookie, '/one').body
    end
  end

  def test_render_does_not_load_session_without_a_flash_read
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    response = request.render { Response.text('page') }
    assert_same response, request.commit_session(response)
    assert_equal 0, store.loads
  end

  def test_only_the_returned_form_redirect_can_store_flash
    ['', 'application/json'].each do |accept|
      config = Facet::SessionConfig.new(Store.new, 60)
      cookie = queue_flash(config, '/original', 'original')
      first = Request.new(accept, cookie, config, method: 'POST')
      first.flash[:notice] = 'replacement'
      Facet::FormResponse.redirect(first, '/discarded')
      response = first.commit_session(Response.json({'location' => '/discarded'}))
      assert_empty response.session_cookie
      assert_equal 'absent', flash_response(config, cookie, '/discarded').body
      first.commit_session(Response.redirect('/plain'))
      assert_equal 'absent', flash_response(config, cookie, '/plain').body

      invalid = Request.new(accept, cookie, config, method: 'POST')
      invalid.flash[:notice] = 'invalid'
      response = invalid.commit_session(Facet::FormResponse.invalid(invalid, errors: {}) { HTML::Fragment.new('<p>Invalid</p>') })
      assert_equal 422, response.code
      assert_equal 1, config.store.writes

      redirect = Facet::FormResponse.redirect(first, '/actual').no_store.with_cookie('theme=dark').with_vary_accept
      response = first.commit_session(redirect)
      expected = accept.empty? ? [303, '/actual'] : [200, '']
      assert_equal expected, [response.code, response.location]
      assert_equal({'location' => '/actual'}, JSON.parse(response.body)) unless accept.empty?
      assert_equal 'absent', flash_response(config, cookie, '/original').body
      assert_equal 'replacement', flash_response(config, cookie, '/actual').body
    end
  end

  def test_unrelated_paths_sessions_and_methods_leave_flash_pending
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')

    assert_equal 'absent', flash_response(config, cookie, '/other').body
    assert_equal 'absent', flash_response(config, '', '/one').body
    assert_equal 'absent', flash_response(config, cookie, '/one', method: 'POST').body
    assert_equal 'hello', flash_response(config, cookie, '/one').body
  end

  def test_unusable_form_destinations_leave_pending_flash_alone
    config = Facet::SessionConfig.new(Store.new, 60)
    ['https://example.test/one', '//example.test/one', '/\\example.test/one', 'one'].each do |location|
      cookie = queue_flash(config, '/one', 'original')
      queue_flash(config, location, 'replacement', cookie: cookie)
      assert_equal 'original', flash_response(config, cookie, '/one').body
    end
  end

  def test_flash_follows_browser_dot_segment_normalization
    config = Facet::SessionConfig.new(Store.new, 60)
    {
      '/a/../one?x#fragment' => '/one',
      '/a/%2e%2E//one/%2F/.%2e/%2e/%252e' => '//one/%252e',
      '/a/.' => '/a/',
      '/a/..' => '/'
    }.each do |location, destination|
      cookie = queue_flash(config, location, 'hello')
      assert_equal 'hello', flash_response(config, cookie, destination).body
    end
  end

  def test_discarded_successful_renders_leave_flash_pending
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    failed = Request.new('', cookie, config, method: 'GET', path: '/one')
    assert_raises(RuntimeError) do
      rendered = failed.render { Response.text(failed.flash.fetch(:notice, 'absent')) }
      assert_equal 'hello', rendered.body
      raise 'handler failed after rendering'
    end

    discarded = Request.new('', cookie, config, method: 'GET', path: '/one')
    ignored = discarded.render { Response.text(discarded.flash.fetch(:notice, 'absent')) }
    assert_equal 'hello', ignored.body
    unrelated = discarded.commit_session(Response.text('Response from handler', 500))
    assert_equal [500, 'Response from handler'], [unrelated.code, unrelated.body]
    assert_equal 'hello', flash_response(config, cookie, '/one').body
  end

  def test_returning_a_copy_of_the_rendered_response_claims_flash
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    first = request.render { Response.text(request.flash.fetch(:notice, 'absent')) }
    request.render { Response.text(request.flash.fetch(:notice, 'absent')) }
    assert_equal 'hello', first.body
    response = request.commit_session(first.no_store.with_cookie('theme=dark'))
    assert_equal ['hello', 'no-store', 'theme=dark'], [response.body, response.cache_control, response.set_cookie]
    assert_equal 'absent', flash_response(config, cookie, '/one').body
  end

  def test_failed_session_commit_leaves_the_rendered_flash_pending
    store = Class.new(Store) do
      def update_if_active(_digest, _changes, _now)
        raise 'session write failed'
      end
    end.new
    config = Facet::SessionConfig.new(store, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    request.session['preference'] = 'new'
    response = request.render { Response.text(request.flash.fetch(:notice, 'absent')) }
    assert_equal 'hello', response.body
    assert_raises(RuntimeError) { request.commit_session(response) }

    assert_equal 'hello', flash_response(config, cookie, '/one').body
  end

  def test_responses_without_a_body_leave_flash_pending
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    attempts = 0
    response = request.render do
      attempts += 1
      Response.text(request.flash.fetch(:notice, 'absent'), 204)
    end
    assert_equal [204, 1], [request.commit_session(response).code, attempts]

    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    response = request.render do
      request.flash[:notice]
      Response.text('')
    end
    assert_equal '', request.commit_session(response).body

    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    response = request.render { Response.text(request.flash.fetch(:notice, 'absent')) }
    assert_equal '', request.commit_session(Response.copy(response, body: '')).body
    assert_equal 'hello', flash_response(config, cookie, '/one').body
  end

  def test_failed_renders_and_renders_without_matching_keys_leave_flash_pending
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    assert_raises(RuntimeError) do
      request.render do
        assert_equal 'hello', request.flash[:notice]
        raise 'render failed'
      end
    end
    assert_nil request.flash[:notice]
    response = request.render { Response.text(request.flash.fetch(:missing, 'absent')) }
    assert_equal 'absent', response.body
    error = flash_response(config, cookie, '/one', code: 404)
    assert_equal [404, 'absent'], [error.code, error.body]
    assert_equal 'hello', flash_response(config, cookie, '/one').body
  end

  def test_mutating_rendered_values_does_not_change_the_claim_snapshot
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', {'summary' => [' hello ']})
    request = Request.new('', cookie, config, method: 'GET', path: '/one')
    response = request.render do
      summary = request.flash.fetch(:notice).fetch('summary').first
      summary.strip!
      Response.text(request.flash[:notice].fetch('summary').first)
    end
    assert_equal 'hello', request.commit_session(response).body
    assert_equal 'absent', flash_response(config, cookie, '/one').body
  end

  def test_overlapping_renders_present_flash_once
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    first = Request.new('', cookie, config, method: 'GET', path: '/one')
    attempts = []
    response = first.render do
      attempts << first.flash.fetch(:notice, 'absent')
      assert_equal 'hello', flash_response(config, cookie, '/one').body if attempts.length == 1
      Response.text(attempts.last)
    end
    assert_equal ['hello'], attempts
    returned = first.commit_session(response.no_store.with_cookie('theme=dark'))
    assert_equal ['hello', 'absent'], attempts
    assert_equal ['absent', 'no-store', 'theme=dark'], [returned.body, returned.cache_control, returned.set_cookie]
    assert_equal 'absent', flash_response(config, cookie, '/one').body
  end

  def test_retry_that_returns_nil_uses_the_normal_not_found_response
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'hello')
    request_class = Class.new(Request) do
      def not_found
        Response.html(HTML::Fragment.new('<p>Not found</p>'), 404).with_vary_accept
      end
    end
    request = request_class.new('', cookie, config, method: 'GET', path: '/one')
    response = request.render do
      notice = request.flash[:notice]
      Response.text(notice) if notice
    end
    assert_equal 'hello', flash_response(config, cookie, '/one').body

    returned = request.commit_session(response.no_store)
    assert_equal [404, 'text/html; charset=utf-8', "<!doctype html>\n<p>Not found</p>", 'no-store', true],
      [returned.code, returned.type, returned.body, returned.cache_control, returned.vary_accept]
  end

  def test_a_stale_render_preserves_the_latest_flash_even_with_identical_values
    config = Facet::SessionConfig.new(Store.new, 60)
    cookie = queue_flash(config, '/one', 'same')
    first = Request.new('', cookie, config, method: 'GET', path: '/one')
    response = first.render do
      notice = first.flash[:notice]
      queue_flash(config, '/one', 'same', cookie: cookie) if notice
      Response.text(notice || 'absent')
    end
    assert_equal 'absent', first.commit_session(response).body
    assert_equal 'same', flash_response(config, cookie, '/one').body
  end

  def test_flash_does_not_claim_a_session_expired_or_revoked_during_rendering
    [true, false].each do |expire|
      store = Store.new
      config = Facet::SessionConfig.new(store, 60)
      cookie = queue_flash(config, '/one', 'hello')
      request = Request.new('', cookie, config, method: 'GET', path: '/one')
      response = request.render do
        notice = request.flash[:notice]
        if notice
          if expire
            store.records.values.first['expires_at'] = Time.now.to_i - 1
          else
            revoked = Request.new('', cookie, config)
            revoked.session.destroy
            revoked.commit_session(Response.text(''))
          end
        end
        Response.text(notice || 'absent')
      end
      assert_equal 'absent', request.commit_session(response).body
      assert_equal 'absent', flash_response(config, cookie, '/one').body
    end
  end

  def test_lifetime_must_be_positive_integer_seconds
    [0, -1, 0.5, 60.0, "60", nil].each do |lifetime|
      assert_raises(ArgumentError) { Facet::SessionConfig.new(Store.new, lifetime) }
    end
  end

  def test_read_does_not_create_a_record_or_cookie
    store = Store.new
    request = Request.new('', '', Facet::SessionConfig.new(store, 3600))
    assert_nil request.session['missing']
    assert_empty request.commit_session(Response.text('ok')).session_cookie
    assert_empty store.records
  end

  def test_fetch_requires_a_key_or_uses_a_read_only_fallback
    store = Store.new
    request = Request.new('', '', Facet::SessionConfig.new(store, 3600))
    session = request.session

    assert_raises(KeyError) { session.fetch('author_id') }
    assert_equal 0, session.fetch('author_id', 0)
    assert_nil session.fetch('author_id', nil)
    assert_equal 'default for author_id', session.fetch('author_id') { |key| "default for #{key}" }
    assert_raises(KeyError) { session.fetch('author_id') }
    assert_empty request.commit_session(Response.text('ok')).session_cookie
    assert_equal 0, store.writes
  end

  def test_fetch_returns_stored_false_and_nil
    session = Request.new('', '', Facet::SessionConfig.new(Store.new, 3600)).session
    session['nil'] = nil
    session['false'] = false

    assert_nil session.fetch('nil', 'default')
    assert_equal false, session.fetch('false') { flunk 'A stored value skips the fallback block' }
  end

  def test_updates_merge_and_stale_writes_cannot_revive_destroyed_sessions
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    first = Request.new('', '', config)
    first.session['one'] = 1
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    left = Request.new('', cookie, config)
    right = Request.new('', cookie, config)
    left.session['two'] = 2
    right.session['three'] = 3
    left.commit_session(Response.text(''))
    right.commit_session(Response.text(''))
    assert_equal 2, Request.new('', cookie, config).session['two']
    assert_equal 3, Request.new('', cookie, config).session['three']
    stale = Request.new('', cookie, config)
    stale.session['four'] = 4
    right.session.destroy
    assert_includes right.commit_session(Response.text('')).session_cookie, 'Max-Age=0'
    stale.commit_session(Response.text(''))
    assert_empty store.records
  end

  def test_regeneration_clears_values_and_revokes_old_token
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    request = Request.new('', '', config)
    request.session['old'] = 1
    old_cookie = request.commit_session(Response.text('')).session_cookie.split(';').first
    rotated = Request.new('', old_cookie, config)
    rotated.session.regenerate
    rotated.session['new'] = 2
    new_cookie = rotated.commit_session(Response.text('')).session_cookie.split(';').first
    refute_equal old_cookie, new_cookie
    assert_nil Request.new('', old_cookie, config).session['old']
    assert_equal 2, Request.new('', new_cookie, config).session['new']
  end

  def test_delete_missing_from_new_session_does_not_create_cookie
    store = Store.new
    request = Request.new('', '', Facet::SessionConfig.new(store, 60))
    assert_nil request.session.delete('absent')
    assert_empty request.commit_session(Response.text('')).session_cookie
    assert_empty store.records
  end

  def test_destroy_then_write_creates_fresh_session
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session['old'] = 1
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    request = Request.new('', cookie, config)
    request.session.destroy
    request.session['new'] = 2
    next_cookie = request.commit_session(Response.text('')).session_cookie.split(';').first
    refute_equal cookie, next_cookie
    assert_nil Request.new('', cookie, config).session['old']
    assert_nil Request.new('', next_cookie, config).session['old']
    assert_equal 2, Request.new('', next_cookie, config).session['new']
  end

  def test_regenerated_session_contains_no_old_key
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session['old'] = 1
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    request = Request.new('', cookie, config)
    request.session.regenerate
    request.session['new'] = 2
    next_cookie = request.commit_session(Response.text('')).session_cookie.split(';').first
    assert_nil Request.new('', next_cookie, config).session['old']
  end

  def test_expired_record_is_not_loaded_or_updated_and_read_only_is_unchanged
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session['old'] = 1
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    read = Request.new('', cookie, config)
    assert_equal 1, read.session['old']
    assert_empty read.commit_session(Response.text('')).session_cookie
    assert_equal 1, store.writes
    store.records.values.first['expires_at'] = Time.now.to_i - 1
    expired = Request.new('', cookie, config)
    assert_nil expired.session['old']
    assert_empty expired.commit_session(Response.text('')).session_cookie
    assert_equal 1, store.writes
  end

  def test_delete_removes_existing_key_and_keeps_other_values
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session['old'] = 1
    first.session['keep'] = 2
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    request = Request.new('', cookie, config)
    assert_equal 1, request.session.delete('old')
    assert_empty request.commit_session(Response.text('')).session_cookie
    loaded = Request.new('', cookie, config).session
    assert_nil loaded['old']
    assert_equal 2, loaded['keep']
  end

  def test_write_after_expiry_cannot_revive_loaded_session
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session['old'] = 1
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    request = Request.new('', cookie, config)
    request.session['new'] = 2
    store.records.values.first['expires_at'] = Time.now.to_i - 1
    request.commit_session(Response.text(''))
    refute store.records.values.first['data'].key?('new')
  end

  def test_session_commit_preserves_custom_cookie
    store = Store.new
    request = Request.new('', '', Facet::SessionConfig.new(store, 60))
    request.session['user'] = 1
    response = request.commit_session(Response.redirect('/').with_cookie('theme=dark; Path=/'))
    head = HTTP.response_head(response, false)
    assert_includes head, "Set-Cookie: theme=dark; Path=/\r\n"
    assert_match(/Set-Cookie: session=[0-9a-f]{64};/, head)
  end

  def test_session_cookie_scope_tracks_base_path_for_create_regenerate_and_clear
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)

    Facet::BasePath.configure("/")
    root_request = Request.new('', '', config)
    root_request.session['user'] = '42'
    root_cookie = root_request.commit_session(Response.text('ok')).session_cookie
    assert_includes root_cookie, '; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600'

    begin
      Facet::BasePath.configure('/my-app')
      mounted_request = Request.new('', root_cookie.split(';').first, config)
      mounted_request.session.regenerate
      mounted_request.session['user'] = '43'
      mounted_cookie = mounted_request.commit_session(Response.text('ok')).session_cookie
      assert_includes mounted_cookie, '; Path=/my-app; HttpOnly; SameSite=Lax; Max-Age=3600'
      assert_equal '43', Request.new('', mounted_cookie.split(';').first, config).session['user']

      clearing_request = Request.new('', mounted_cookie.split(';').first, config)
      clearing_request.session.destroy
      cleared_cookie = clearing_request.commit_session(Response.text('ok')).session_cookie
      assert_includes cleared_cookie, 'session=; Path=/my-app; HttpOnly; SameSite=Lax; Max-Age=0'
    ensure
      Facet::BasePath.configure("/")
    end
  end

  def test_write_creates_cookie_and_later_request_reads_value
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    request = Request.new('', '', config)
    request.session['user'] = '42'
    response = request.commit_session(Response.redirect('/'))
    cookie = response.session_cookie.split(';').first
    assert_match(/\Asession=[0-9a-f]{64}\z/, cookie)
    assert_equal '42', Request.new('', cookie, config).session['user']
    refute store.records.key?(cookie.split('=').last)
  end

  private

  def queue_flash(config, path, value, cookie: '')
    request = Request.new('', cookie, config, method: 'POST')
    request.flash[:notice] = value
    response = request.commit_session(Facet::FormResponse.redirect(request, path))
    response.session_cookie.split(';').first || cookie
  end

  def flash_response(config, cookie, path, method: 'GET', code: 200)
    request = Request.new('', cookie, config, method: method, path: path)
    response = request.render { Response.text(request.flash.fetch(:notice, 'absent'), code) }
    request.commit_session(response)
  end
end
