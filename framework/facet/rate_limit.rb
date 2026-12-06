# frozen_string_literal: true

require_relative '../response'

module Facet
  # A reusable request policy backed by an application-supplied atomic store.
  class RateLimit
    def initialize(name, limit:, window:, key:)
      raise ArgumentError, 'rate limit name must be a nonempty string' unless name.is_a?(String) && !name.empty?
      raise ArgumentError, 'rate limit must be a positive integer' unless limit.is_a?(Integer) && limit.positive?
      raise ArgumentError, 'rate limit window must be a positive integer' unless window.is_a?(Integer) && window.positive?
      raise ArgumentError, 'rate limit key must be callable' unless key.respond_to?(:call)

      @name = name.dup.freeze
      @limit = limit
      @window = window
      @key = key
    end

    def call(request)
      retry_after = request.rate_limit_store.consume(@name, @key.call(request), @limit, @window)
      return nil if retry_after.nil?
      unless retry_after.is_a?(Integer) && retry_after.positive?
        raise 'rate limit store must return nil or a positive integer retry time'
      end

      Response.new(429, 'text/plain; charset=utf-8', 'Too many requests', '',
                   cache_control: 'no-store', retry_after: retry_after.to_s)
    end
  end
end
