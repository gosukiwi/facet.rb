require "json"
require "securerandom"

module Facet
  class Flash
    NO_DEFAULT = Object.new.freeze
    EMPTY = {}.freeze
    private_constant :NO_DEFAULT, :EMPTY

    def initialize(session, path)
      @session = session
      @path = path
      @queued = {}
      @presentations = {}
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

    def stage(response, view)
      id = SecureRandom.hex(16)
      @presentations[id] = [@incoming, view]
      Response.copy(response, flash_render_id: id)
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

      path = navigation_path(Response.navigation_location(response))
      @session.queue_flash(path, @queued) if path
    end

    def finish_render(response)
      return response if @presentations.empty?

      presentation = @presentations[Response.flash_render_id(response)]
      @presentations.clear
      return response unless presentation && Response.successful_with_body?(response)

      incoming, view = presentation
      return response if @session.claim_flash(incoming)

      begin
        begin_render
        suppress
        view.call
      ensure
        end_render
      end
    end

    private

    def navigation_path(location)
      path = location.split(/[?#]/, 2).first
      return nil unless path && path.start_with?("/") && !path.start_with?("//") && !path.match?(/[\\\\\x00-\x20\x7f]/)

      # Browsers remove literal and percent-encoded dot segments before sending the GET.
      segments = path.delete_prefix("/").split("/", -1)
      normalized = []
      segments.each_with_index do |segment, index|
        case segment.downcase.gsub("%2e", ".")
        when ".."
          normalized.pop
        when "."
        else
          normalized << segment
          next
        end
        normalized << "" if index == segments.length - 1
      end
      "/" + normalized.join("/")
    end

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
