require 'digest'
require 'securerandom'
require_relative 'facet/base_path'

module Facet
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

  class Session
    COOKIE_NAME = 'session'
    FLASH_KEY = '__facet_flash'
    private_constant :FLASH_KEY
    NO_DEFAULT = Object.new.freeze
    private_constant :NO_DEFAULT

    def initialize(config, token)
      @config = config
      @token = token
      @loaded = false
      @data = {}
      @changes = {}
      @regenerated = false
      @destroyed = false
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
      @regenerated = true if @destroyed
      @destroyed = false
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

    def queue_flash(path, values)
      load_data
      return if @destroyed

      self[FLASH_KEY] = { 'id' => SecureRandom.hex(16), 'path' => path, 'values' => values }
    end

    def pending_flash(path)
      load_data
      return nil if @regenerated || @destroyed

      pending = @data[FLASH_KEY]
      pending if pending.is_a?(Hash) && pending['path'] == path
    end

    def claim_flash(expected)
      claimed = @config.store.delete_value_if_active(@digest, FLASH_KEY, expected, Time.now.to_i)
      @data.delete(FLASH_KEY) if @data[FLASH_KEY] == expected
      claimed
    end

    def regenerate
      load_data
      @data = {}
      @changes = {}
      @regenerated = true
      @destroyed = false
    end

    def destroy
      load_data
      @data = {}
      @changes = {}
      @destroyed = true
      @regenerated = false
    end

    def commit(response)
      return response unless @loaded

      if @destroyed
        @config.store.delete(@digest) if @digest
        return response.with_session_cookie(cookie('', 0))
      end
      return response if @changes.empty? && !@regenerated

      if @digest && !@regenerated
        @config.store.update_if_active(@digest, @changes, Time.now.to_i)
        return response
      end
      token = SecureRandom.hex(32)
      expires_at = Time.now.to_i + @config.lifetime_seconds
      @config.store.replace(@digest, Digest::SHA256.hexdigest(token), @data, expires_at)
      response.with_session_cookie(cookie(token, @config.lifetime_seconds))
    end

    private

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
