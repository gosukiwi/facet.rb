# frozen_string_literal: true

require 'digest'
require 'securerandom'
require 'uri'
require_relative '../response'

module Facet
  # Starts and validates a server-side OAuth authorization code flow with PKCE.
  class OAuth
    # Carries the authorization credentials or a callback error.
    class Result
      attr_reader :code_verifier, :error

      def initialize(code, code_verifier, error = nil)
        @authorization_code = code
        @code_verifier = code_verifier
        @error = error
      end

      def code
        @authorization_code
      end
    end

    ATTEMPT_LIFETIME = 600
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze
    private_constant :ATTEMPT_LIFETIME, :LOOPBACK_HOSTS

    def initialize(provider:, authorization_url:, client_id:, redirect_uri:, scopes:)
      @session_key = "__facet_oauth:#{provider}"
      @authorization_url = endpoint(authorization_url, 'authorization_url')
      endpoint(redirect_uri, 'redirect_uri', allow_loopback: true)
      @client_id = client_id.dup.freeze
      @redirect_uri = redirect_uri.dup.freeze
      @scope = scopes.join(' ')
    end

    def redirect(request)
      state = SecureRandom.hex(32)
      verifier = SecureRandom.hex(32)
      request.session[@session_key] = {
        'state' => state,
        'code_verifier' => verifier,
        'expires_at' => Time.now.to_i + ATTEMPT_LIFETIME
      }
      Response.redirect(authorization_location(state, verifier)).no_store
    end

    def callback(request)
      params = request.query_params
      attempt = claim_attempt(request.session, params['state'])
      return Result.new(nil, nil, :invalid_callback) unless attempt && attempt['expires_at'] > Time.now.to_i

      callback_result(params, attempt['code_verifier'])
    end

    private

    def endpoint(value, name, allow_loopback: false)
      uri = URI.parse(value)
      allowed_scheme = uri.scheme == 'https' || (allow_loopback && loopback_http?(uri))
      return uri if allowed_scheme && valid_endpoint_address?(uri)

      raise ArgumentError, "#{name} must be an absolute HTTPS URL#{' or loopback HTTP URL' if allow_loopback}"
    rescue URI::Error
      raise ArgumentError, "invalid #{name}"
    end

    def valid_endpoint_address?(uri)
      uri.host && !uri.host.empty? && !uri.userinfo && !uri.fragment
    end

    def loopback_http?(uri)
      uri.scheme == 'http' && LOOPBACK_HOSTS.include?(uri.host.to_s.downcase)
    end

    def callback_result(params, verifier)
      error = params['error']
      return Result.new(nil, nil, :denied) if error == 'access_denied'
      return Result.new(nil, nil, :provider_error) if error

      code = params['code']
      return Result.new(nil, nil, :invalid_callback) unless code.is_a?(String) && !code.empty?

      Result.new(code, verifier)
    end

    def claim_attempt(session, state)
      attempt = session[@session_key]
      return unless attempt.is_a?(Hash) && state_matches?(attempt['state'], state)

      attempt if session.claim_value(@session_key, attempt)
    end

    def state_matches?(expected, actual)
      return false unless expected.is_a?(String) && actual.is_a?(String) && expected.bytesize == actual.bytesize

      # Inspect every byte of a state of the expected length before deciding whether it matches.
      difference = 0
      expected.bytesize.times { |index| difference |= expected.getbyte(index) ^ actual.getbyte(index) }
      difference.zero?
    end

    def authorization_location(state, verifier)
      url = @authorization_url.dup
      params = authorization_params(state, verifier)
      options = provider_options(url.query, params)
      url.query = (options << URI.encode_www_form(params)).join('&')
      url.to_s
    end

    def provider_options(query, params)
      query.to_s.split('&', -1).reject do |option|
        # Decode only the key so the provider receives its values as configured.
        key = URI.decode_www_form(option.partition('=').first).first&.first
        params.key?(key) || key == 'code_verifier'
      end
    end

    def authorization_params(state, verifier)
      {
        'client_id' => @client_id,
        'redirect_uri' => @redirect_uri,
        'scope' => @scope,
        'response_type' => 'code',
        'state' => state,
        'code_challenge_method' => 'S256',
        'code_challenge' => Digest::SHA256.base64digest(verifier).tr('+/', '-_').delete('=')
      }
    end
  end
end
