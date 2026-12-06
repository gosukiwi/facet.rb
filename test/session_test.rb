require 'minitest/autorun'
require_relative '../framework/facet'

class SessionTest < Minitest::Test
  class Store
    attr_reader :records, :writes
    def initialize
      @records = {}
      @writes = 0
    end
    def load(digest)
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

  def test_flash_is_claimed_once_after_successful_render
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session.set_flash_notice('/posts/1', 'Draft created.')
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    left = Request.new('', cookie, config).session
    right = Request.new('', cookie, config).session
    assert_nil left.with_flash_notice('/other') { |notice| notice }
    assert_raises(RuntimeError) { left.with_flash_notice('/posts/1') { raise 'render failed' } }
    assert_equal 'Draft created.', right.with_flash_notice('/posts/1') { |notice| notice }
    assert_nil left.with_flash_notice('/posts/1') { |notice| notice }
  end

  def test_mutating_rendered_notice_does_not_change_the_claim_snapshot
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session.set_flash_notice('/one', ' hello ')
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    session = Request.new('', cookie, config).session
    assert_equal 'hello', session.with_flash_notice('/one') { |notice| notice&.strip! }
    assert_nil Request.new('', cookie, config).session.with_flash_notice('/one') { |notice| notice }
  end

  def test_flash_replacement_and_same_request_consumption
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    first = Request.new('', '', config)
    first.session.set_flash_notice('/one', 'same')
    cookie = first.commit_session(Response.text('')).session_cookie.split(';').first
    stale = Request.new('', cookie, config).session
    assert_nil stale.with_flash_notice('/other') { |notice| notice }
    current = Request.new('', cookie, config)
    current.session.set_flash_notice('/one', 'same')
    current.commit_session(Response.text(''))
    assert_nil stale.with_flash_notice('/one') { |notice| notice }
    assert_equal 'same', Request.new('', cookie, config).session.with_flash_notice('/one') { |notice| notice }

    current = Request.new('', cookie, config)
    current.session.set_flash_notice('/two', 'local')
    assert_nil current.session.with_flash_notice('/two') { |notice| notice }
    current.commit_session(Response.text(''))
    assert_equal 'local', Request.new('', cookie, config).session.with_flash_notice('/two') { |notice| notice }
  end

  def test_flash_does_not_claim_an_expired_session
    store = Store.new
    config = Facet::SessionConfig.new(store, 60)
    request = Request.new('', '', config)
    request.session.set_flash_notice('/one', 'hello')
    cookie = request.commit_session(Response.text('')).session_cookie.split(';').first
    loaded = Request.new('', cookie, config).session
    loaded.with_flash_notice('/other') { |notice| notice }
    store.records.values.first['expires_at'] = Time.now.to_i - 1
    assert_nil loaded.with_flash_notice('/one') { |notice| notice }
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
end
