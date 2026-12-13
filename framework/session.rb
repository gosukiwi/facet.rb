# frozen_string_literal: true

require 'digest'
require 'securerandom'
require_relative 'facet/base_path'

module Facet
  # Holds the durable session store and session lifetime.
  class SessionConfig
    attr_reader :store, :lifetime_seconds

    def initialize(store, lifetime_seconds)
      unless lifetime_seconds.is_a?(Integer) && lifetime_seconds.positive?
        raise ArgumentError, 'session lifetime must be a positive integer in seconds'
      end

      @store = store
      @lifetime_seconds = lifetime_seconds
    end
  end

  # Keeps pending flash in session data and claims it through the durable store.
  module SessionFlash
    FLASH_KEY = '__facet_flash'
    private_constant :FLASH_KEY

    def queue_flash(path, values)
      load_data
      return if @state == :destroyed

      self[FLASH_KEY] = { 'id' => SecureRandom.hex(16), 'path' => path, 'values' => values }
    end

    def pending_flash(path)
      load_data
      return nil unless @state == :existing

      pending = @data[FLASH_KEY]
      pending if pending.is_a?(Hash) && pending['path'] == path
    end

    def claim_flash(expected)
      claim_value(FLASH_KEY, expected)
    end
  end

  # Tracks session changes and commits them after a request finishes.
  class Session
    include SessionFlash

    COOKIE_NAME = 'session'
    NO_DEFAULT = Object.new.freeze
    private_constant :NO_DEFAULT

    def initialize(config, token)
      @config = config
      @token = token
      @data = {}
      @changes = {}
      @state = :existing
      @loaded = false
    end

    def [](key)
      load_data
      @data[key]
    end

    def fetch(key, default = NO_DEFAULT)
      load_data
      return @data[key] if @data.key?(key)
      return yield(key) if block_given?
      return default unless NO_DEFAULT.equal?(default)

      raise KeyError, "key not found: #{key.inspect}"
    end

    def []=(key, value)
      check_key(key)
      load_data
      @state = :regenerated if @state == :destroyed
      @data[key] = value
      @changes[key] = [true, value]
    end

    def delete(key)
      check_key(key)
      load_data
      return nil unless @data.key?(key)

      @changes[key] = [false, nil]
      @data.delete(key)
    end

    # Claims a persisted value immediately, before the request commits its other changes.
    def claim_value(key, expected)
      check_key(key)
      load_data
      return false unless @digest && @state == :existing && @data.key?(key) && @data[key] == expected
      return false if @changes.key?(key)

      claimed = @config.store.delete_value_if_active(@digest, key, expected, Time.now.to_i)
      @data.delete(key)
      claimed
    end

    def regenerate
      reset(:regenerated)
    end

    def destroy
      reset(:destroyed)
    end

    def commit(response)
      return response unless @loaded
      return revoke(response) if @state == :destroyed
      return response if @changes.empty? && @state != :regenerated
      return replace(response) if @digest.nil? || @state == :regenerated

      @config.store.update_if_active(@digest, @changes, Time.now.to_i)
      response
    end

    private

    def reset(state)
      load_data
      @data = {}
      @changes = {}
      @state = state
    end

    def revoke(response)
      @config.store.delete(@digest) if @digest
      response.with_session_cookie(cookie('', 0))
    end

    def replace(response)
      token = SecureRandom.hex(32)
      lifetime = @config.lifetime_seconds
      @config.store.replace(@digest, Digest::SHA256.hexdigest(token), @data, Time.now.to_i + lifetime)
      response.with_session_cookie(cookie(token, lifetime))
    end

    def cookie(token, max_age)
      "#{COOKIE_NAME}=#{token}; Path=#{Facet::BasePath.current}; HttpOnly; SameSite=Lax; Max-Age=#{max_age}"
    end

    def check_key(key)
      raise ArgumentError, 'session keys must be strings' unless key.is_a?(String)
    end

    def load_data
      return if @loaded

      @loaded = true
      return unless @token.match?(/\A[0-9a-f]{64}\z/)

      digest = Digest::SHA256.hexdigest(@token)
      record = @config.store.load(digest)
      return unless record && record['expires_at'] > Time.now.to_i

      @digest = digest
      @data = record['data'].dup
    end
  end
end
