# frozen_string_literal: false

require 'securerandom'
require_relative 'facet/reporting'

module HTTP
  # Collects request metadata for diagnostics.
  class RequestReport
    attr_reader :id
    attr_writer :route, :query_pairs

    def initialize(method, received_at, rejected)
      @id = SecureRandom.hex(16).freeze
      @method = method.byteslice(0, 64).freeze
      @received_at = received_at
      @route = rejected ? 'rejected' : 'unmatched'
      @config = Facet::Reporting.config
      @query_pairs = []
      @query = {}
      @response_ready = nil
      @completed = false
    end

    def match(route)
      @route = route.freeze
      @query = @config.query_values(route, @query_pairs)
      @query_pairs = []
    end

    def response_ready
      @response_ready ||= (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @received_at) * 1000
    end

    def complete(status, error)
      return if @completed

      @completed = true
      fields = { 'request_id' => @id, 'method' => @method, 'route' => @route,
                 'status' => status, 'duration_ms' => response_ready }
      if error
        fields['exception_class'] = Facet::Reporting.exception_class(error)
        @config.report(error, fields.merge('event' => 'request'))
      end
      fields['query'] = @query unless @query.empty?
      @config.emit(error ? :error : :info, 'request', fields)
    end
  end
end
