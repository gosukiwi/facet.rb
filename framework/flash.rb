require "json"

module Facet
  class Flash
    NO_DEFAULT = Object.new.freeze
    EMPTY = {}.freeze
    private_constant :NO_DEFAULT, :EMPTY

    def initialize(session, path)
      @session = session
      @path = path
      @queued = {}
      @rendering = false
      @incoming = nil
      @values = nil
      @accessed = false
    end

    def [](key)
      name = normalize(key)
      values = incoming_values
      @accessed = true if values.key?(name)
      values[name]
    end

    def fetch(key, default = NO_DEFAULT)
      name = normalize(key)
      values = incoming_values
      if values.key?(name)
        @accessed = true
        return values[name]
      end
      return yield(key) if block_given?
      return default unless NO_DEFAULT.equal?(default)

      raise KeyError, "key not found: #{key.inspect}"
    end

    def []=(key, value)
      raise "sessions are not configured" unless @session

      @queued[normalize(key)] = value
    end

    def rendering?
      @rendering
    end

    def begin_render
      @rendering = true
    end

    def accessed?
      @accessed
    end

    def claim
      @session.claim_flash(@incoming)
    end

    def suppress
      @values = EMPTY
    end

    def end_render
      @rendering = false
      @incoming = nil
      @values = nil
      @accessed = false
    end

    def commit(response)
      return if @queued.empty?

      path = Response.navigation_location(response).split(/[?#]/, 2).first
      return unless path && path.start_with?("/") && !path.start_with?("//") && !path.match?(/[\\\\\x00-\x20\x7f]/)

      @session.queue_flash(path, @queued)
    end

    private

    def normalize(key)
      return key.to_s if key.is_a?(String) || key.is_a?(Symbol)

      raise ArgumentError, "flash keys must be strings or symbols"
    end

    def incoming_values
      return EMPTY unless @rendering && @session && @path
      return @values if @values

      @incoming = @session.pending_flash(@path)
      @values = @incoming ? JSON.parse(JSON.generate(@incoming["values"])) : EMPTY
    end
  end
end
