require 'minitest/autorun'
require_relative '../framework/facet'

class SessionTest < Minitest::Test
  class Store
    attr_reader :records
    def initialize
      @records = {}
    end
    def load(digest)
      @records[digest]
    end
    def replace(old_digest, new_digest, data, expires_at)
      @records.delete(old_digest) if old_digest
      @records[new_digest] = { 'data' => data, 'expires_at' => expires_at }
    end
    def update_if_active(digest, changes, now)
      record = @records[digest]
      return unless record && record['expires_at'] > now
      changes.each { |key, change| change[0] ? record['data'][key] = change[1] : record['data'].delete(key) }
    end
    def delete(digest)
      @records.delete(digest)
    end
  end

  def test_read_does_not_create_a_record_or_cookie
    store = Store.new
    request = Request.new('', '', Facet::SessionConfig.new(store, 3600))
    assert_nil request.session['missing']
    assert_empty request.commit_session(Response.text('ok')).set_cookie
    assert_empty store.records
  end

  def test_updates_merge_and_stale_writes_cannot_revive_destroyed_sessions
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    first = Request.new('', '', config)
    first.session['one'] = 1
    cookie = first.commit_session(Response.text('')).set_cookie.split(';').first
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
    assert_includes right.commit_session(Response.text('')).set_cookie, 'Max-Age=0'
    stale.commit_session(Response.text(''))
    assert_empty store.records
  end

  def test_regeneration_clears_values_and_revokes_old_token
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    request = Request.new('', '', config)
    request.session['old'] = 1
    old_cookie = request.commit_session(Response.text('')).set_cookie.split(';').first
    rotated = Request.new('', old_cookie, config)
    rotated.session.regenerate
    rotated.session['new'] = 2
    new_cookie = rotated.commit_session(Response.text('')).set_cookie.split(';').first
    refute_equal old_cookie, new_cookie
    assert_nil Request.new('', old_cookie, config).session['old']
    assert_equal 2, Request.new('', new_cookie, config).session['new']
  end

  def test_write_creates_cookie_and_later_request_reads_value
    store = Store.new
    config = Facet::SessionConfig.new(store, 3600)
    request = Request.new('', '', config)
    request.session['user'] = '42'
    response = request.commit_session(Response.redirect('/'))
    cookie = response.set_cookie.split(';').first
    assert_match(/\Asession=[0-9a-f]{64}\z/, cookie)
    assert_equal '42', Request.new('', cookie, config).session['user']
    refute store.records.key?(cookie.split('=').last)
  end
end
