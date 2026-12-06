# frozen_string_literal: false

require 'json'
require 'securerandom'
require_relative 'flash_destination'

module Facet
  # Queues redirect messages and claims them after a successful destination render.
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
      raise 'sessions are not configured' unless @session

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

      path = FlashDestination.path(Response.navigation_location(response))
      @session.queue_flash(path, @queued) if path
    end

    def finish_render(response)
      return response if @presentations.empty?

      presentation = @presentations[Response.flash_render_id(response)]
      @presentations.clear
      return response unless presentation && Response.successful_with_body?(response)

      incoming, view = presentation
      return response if @session.claim_flash(incoming)

      render_without_flash(view)
    end

    private

    def render_without_flash(view)
      begin_render
      suppress
      view.call
    ensure
      end_render
    end

    def normalize(key)
      return key.to_s if key.is_a?(String) || key.is_a?(Symbol)

      raise ArgumentError, 'flash keys must be strings or symbols'
    end

    def incoming_values
      return EMPTY unless @rendering && @session && @path
      return @values if @values

      @incoming = @session.pending_flash(@path)
      @values = @incoming ? JSON.parse(JSON.generate(@incoming['values'])) : EMPTY
    end
  end
end
