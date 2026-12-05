require 'digest'
require 'securerandom'

module Facet
  class SessionConfig
    attr_reader :store, :lifetime_seconds

    def initialize(store, lifetime_seconds)
      raise ArgumentError, 'session lifetime must be positive' unless lifetime_seconds > 0
      @store = store
      @lifetime_seconds = lifetime_seconds
    end
  end

  class SessionSlot
    attr_reader :operations, :config
    def initialize(operations, config)
      @operations = operations
      @config = config
    end
  end

  class Session
    COOKIE_NAME = "session"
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
        return response.with_session_cookie("#{COOKIE_NAME}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0")
      end
      return response if @changes.empty? && !@regenerated
      if @digest && !@regenerated
        @config.store.update_if_active(@digest, @changes, Time.now.to_i)
        return response
      end
      token = SecureRandom.hex(32)
      expires_at = Time.now.to_i + @config.lifetime_seconds
      @config.store.replace(@digest, Digest::SHA256.hexdigest(token), @data, expires_at)
      response.with_session_cookie("#{COOKIE_NAME}=#{token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=#{@config.lifetime_seconds}")
    end

    private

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
