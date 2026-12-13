# frozen_string_literal: true

require 'minitest/autorun'
require 'sqlite3'
require_relative '../framework/facet/oauth'
require_relative '../framework/facet'
require_relative '../framework/facet/session/sql'
require_relative 'support/route_fixture'
require_relative 'support/oauth_fixture'

class OAuthTest < Minitest::Test
  def setup
    @db = SQLite3::Database.new(':memory:')
    @db.execute_batch(File.read(File.expand_path('../framework/facet/session/schema/sqlite.up.sql', __dir__)))
    @config = Facet::SessionConfig.new(Facet::Session::SQLStore.new(@db), 3600)
  end

  def teardown
    @db.close
  end

  def test_redirect_sets_authorization_parameters_and_preserves_provider_options
    oauth = flow(authorization_url: 'https://provider.test/authorize?prompt=select_account&tag=a&tag=b&state=old' \
                                    '&client_id=old&code_verifier=old')
    response = start(oauth)
    location = URI(response.location)
    pairs = URI.decode_www_form(location.query)
    params = pairs.to_h

    assert_equal 303, response.code
    assert_equal 'no-store', response.cache_control
    assert_equal 'https://provider.test/authorize', location.to_s.split('?').first
    assert_equal 'select_account', params['prompt']
    assert_equal [['tag', 'a'], ['tag', 'b']], pairs.select { |key, _| key == 'tag' }
    assert_equal [['client_id', 'client id']], pairs.select { |key, _| key == 'client_id' }
    assert_equal [['state', params['state']]], pairs.select { |key, _| key == 'state' }
    assert_equal 'https://app.test/auth/google/callback', params['redirect_uri']
    assert_equal 'openid email', params['scope']
    assert_equal 'code', params['response_type']
    assert_equal 'S256', params['code_challenge_method']
    assert_match(/\A[A-Za-z0-9_-]{43}\z/, params['code_challenge'])
    refute_empty params.fetch('state')
    refute params.key?('code_verifier')
  end

  def test_redirect_preserves_encoded_provider_options_verbatim
    provider_options = %w[provider_context=%FF label=left%20right flag label=raw+space %6Dode=%2f]
    url = "https://provider.test/authorize?#{provider_options.join('&')}&%73tate=old&client%5fid=old&code%5fverifier=old"

    query = URI(start(flow(authorization_url: url)).location).query

    assert_equal provider_options, query.split('&').first(provider_options.length)
    params = URI.decode_www_form(query)
    assert_equal ['client id'], params.filter_map { |key, value| value if key == 'client_id' }
    states = params.filter_map { |key, value| value if key == 'state' }
    assert_equal 1, states.length
    refute_equal 'old', states.first
    refute params.any? { |key, _| key == 'code_verifier' }
  end

  def test_redirect_encodes_the_challenge_as_unpadded_base64url
    oauth = flow
    request = Request.new('', '', @config)
    redirect = with_fixed_random_bytes { oauth.redirect(request) }
    response = request.commit_session(redirect)
    params = authorization_params(response)
    callback = callback_request(response_cookie(response), 'state' => params['state'], 'code' => 'code')

    result = oauth.callback(callback)

    assert_nil result.error
    base64 = [Digest::SHA256.digest(result.code_verifier)].pack('m0')
    assert_includes base64, '+'
    assert_includes base64, '/'
    assert_equal base64.gsub('+', '-').gsub('/', '_').delete_suffix('='), params['code_challenge']
  end

  def test_callback_returns_the_code_and_matching_verifier_once
    oauth = flow
    response = start(oauth)
    params = authorization_params(response)
    cookie = response_cookie(response)
    request = callback_request(cookie, 'state' => params['state'], 'code' => 'code from provider')

    result = oauth.callback(request)

    assert_nil result.error
    assert_equal 'code from provider', result.code
    assert_match(/\A[A-Za-z0-9._~-]{43,128}\z/, result.code_verifier)
    refute_includes response.location, result.code_verifier
    challenge = [Digest::SHA256.digest(result.code_verifier)].pack('m0').tr('+/', '-_').delete_suffix('=')
    assert_equal params['code_challenge'], challenge
    assert_failure :invalid_callback, oauth.callback(request)
    assert_failure :invalid_callback, oauth.callback(callback_request(cookie, request.query_params))
  end

  def test_overlapping_callbacks_claim_the_same_loaded_attempt_only_once
    oauth = flow
    response = start(oauth)
    cookie = response_cookie(response)
    params = { 'state' => authorization_params(response)['state'], 'code' => 'one-use' }
    first = callback_request(cookie, params)
    second = callback_request(cookie, params)
    first.session.fetch('unrelated', nil)
    second.session.fetch('unrelated', nil)

    assert_nil oauth.callback(first).error
    assert_failure :invalid_callback, oauth.callback(second)
  end

  def test_state_must_match_the_pending_attempt_in_the_same_session
    oauth = flow
    original = start(oauth)
    other = start(oauth)
    state = authorization_params(original)['state']
    other_state = authorization_params(other)['state']
    refute_equal state, other_state

    cookie = response_cookie(original)
    [
      ['', { 'state' => state }],
      [response_cookie(other), { 'state' => state }],
      [cookie, { 'state' => other_state }],
      [cookie, {}]
    ].each do |session_cookie, params|
      request = callback_request(session_cookie, params.merge('code' => 'code from provider'))
      assert_failure :invalid_callback, oauth.callback(request)
    end
    assert_nil oauth.callback(callback_request(cookie, 'state' => state, 'code' => 'correct')).error
    assert_nil oauth.callback(callback_request(response_cookie(other), 'state' => other_state, 'code' => 'correct')).error
  end

  def test_start_replaces_only_the_pending_attempt_for_its_provider
    google = flow
    other_provider = flow(provider: :other)
    original = start(google)
    cookie = response_cookie(original)
    original_state = authorization_params(original)['state']
    other = start(other_provider, cookie)
    other_state = authorization_params(other)['state']

    stale = callback_request(cookie, 'state' => original_state, 'code' => 'stale')
    stale.session.fetch('unrelated', nil)
    replacement = start(google, cookie)
    replacement_state = authorization_params(replacement)['state']
    refute_equal original_state, replacement_state
    refute_equal authorization_params(original)['code_challenge'], authorization_params(replacement)['code_challenge']

    assert_failure :invalid_callback, google.callback(stale)
    assert_failure :invalid_callback, google.callback(callback_request(cookie, stale.query_params))
    assert_failure :invalid_callback, google.callback(callback_request(cookie, 'state' => other_state, 'code' => 'wrong'))
    assert_nil google.callback(callback_request(cookie, 'state' => replacement_state, 'code' => 'google')).error
    assert_nil other_provider.callback(callback_request(cookie, 'state' => other_state, 'code' => 'other')).error
  end

  def test_matching_state_is_consumed_on_denial_provider_error_or_missing_code
    [
      [:denied, { 'error' => 'access_denied', 'code' => 'unexpected' }],
      [:provider_error, { 'error' => 'temporarily_unavailable' }],
      [:invalid_callback, { 'code' => '' }],
      [:invalid_callback, {}]
    ].each do |error, params|
      oauth = flow
      response = start(oauth)
      cookie = response_cookie(response)
      state = authorization_params(response)['state']
      assert_failure error, oauth.callback(callback_request(cookie, params.merge('state' => state)))
      assert_failure :invalid_callback, oauth.callback(callback_request(cookie, 'state' => state, 'code' => 'replay'))
    end
  end

  def test_attempt_expires_after_ten_minutes
    oauth = flow
    now = Time.at(1_800_000_000)
    expired, valid = with_time(now) { [start(oauth), start(oauth)] }
    expired_params = { 'state' => authorization_params(expired)['state'], 'code' => 'expired' }
    valid_params = { 'state' => authorization_params(valid)['state'], 'code' => 'valid' }

    with_time(now + 600) do
      assert_failure :invalid_callback, oauth.callback(callback_request(response_cookie(expired), expired_params))
    end
    with_time(now + 599) do
      assert_failure :invalid_callback, oauth.callback(callback_request(response_cookie(expired), expired_params))
      assert_nil oauth.callback(callback_request(response_cookie(valid), valid_params)).error
    end
  end

  def test_authorization_url_requires_an_absolute_https_endpoint
    ['/authorize', 'https:///authorize', 'http://localhost/authorize', 'https://user@provider.test/authorize',
     'https://provider.test/authorize#fragment'].each do |url|
      assert_raises(ArgumentError) { flow(authorization_url: url) }
    end
  end

  def test_redirect_uri_requires_https_or_a_loopback_http_address
    ['/callback', 'https:///callback', 'http://app.test/callback', 'http://localhost.app.test/callback',
     'https://app.test/callback#fragment'].each do |uri|
      assert_raises(ArgumentError) { flow(redirect_uri: uri) }
    end
    %w[localhost 127.0.0.1 [::1]].each do |host|
      uri = "http://#{host}:8080/auth/google/callback"
      assert_equal uri, authorization_params(start(flow(redirect_uri: uri)))['redirect_uri']
    end
  end

  private

  def with_fixed_random_bytes
    original_random_bytes = SecureRandom.method(:random_bytes)
    SecureRandom.define_singleton_method(:random_bytes) { |length| "\x06".b * length }
    yield
  ensure
    SecureRandom.define_singleton_method(:random_bytes, original_random_bytes)
  end

  def with_time(time)
    original_now = Time.method(:now)
    Time.define_singleton_method(:now) { time }
    yield
  ensure
    Time.define_singleton_method(:now, original_now)
  end

  def flow(provider: :google, **options)
    Facet::OAuth.new(
      provider: provider,
      authorization_url: 'https://provider.test/authorize',
      client_id: 'client id',
      redirect_uri: "https://app.test/auth/#{provider}/callback",
      scopes: %w[openid email],
      **options
    )
  end

  def authorization_params(response)
    URI.decode_www_form(URI(response.location).query).to_h
  end

  def response_cookie(response)
    response.session_cookie.split(';').first
  end

  def callback_request(cookie, params)
    Request.new('', cookie, @config, query_params: params)
  end

  def assert_failure(error, result)
    assert_equal error, result.error
    assert_nil result.code
    assert_nil result.code_verifier
  end

  def start(oauth, cookie = '')
    request = Request.new('', cookie, @config)
    request.commit_session(oauth.redirect(request))
  end
end

class OAuthRoutesTest < Minitest::Test
  include RouteFixture
  include OAuthFixture

  def test_callback_uses_query_code_when_the_route_captures_code
    write_oauth_app(@root)
    build!
    callback_path = '/tenant/auth/google/callback'

    [nil, 'provider-code'].each do |code|
      redirect = dispatch('GET', '/auth/google')
      state = URI.decode_www_form(URI(redirect[3]).query).to_h.fetch('state')
      cookie = redirect[4].split(';').first
      params = { 'state' => state }
      params['code'] = code if code
      status, _, body = dispatch('GET', callback_path, params, cookie: cookie)

      if code
        assert_equal 200, status
        assert_equal ['tenant', code], JSON.parse(body).first(2)
      else
        assert_equal [400, 'invalid_callback'], [status, body]
      end
    end
  end
end
