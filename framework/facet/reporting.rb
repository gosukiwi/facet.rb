# frozen_string_literal: false

require 'json'

module Facet
  # Configures native request reporting and redaction.
  module Reporting
    def self.configure(config)
      unless config.nil? || config.is_a?(Config)
        raise ArgumentError,
              'Application.reporting must return a Facet::Reporting::Config or nil'
      end

      @config = config || Config.new
    end

    def self.config
      @config ||= Config.new
    end

    def self.exception_class(error)
      error.class.name.to_s.byteslice(0, 128).dup.force_encoding('UTF-8').scrub('').freeze
    end

    # Selects which request information reaches the configured reporter.
    class Config
      LEVELS = { 'debug' => 0, 'info' => 1, 'warn' => 2, 'error' => 3 }.freeze
      VALUE_BYTES = 256
      TOTAL_BYTES = 2048
      MAX_VALUES = 8

      def initialize(level: :info, reporter: nil, query: {})
        @level = level.to_s
        raise ArgumentError, 'Invalid reporting level' unless LEVELS.key?(@level)

        @reporter = reporter
        @query = snapshot_query(query)
      end

      # Fields and context must contain only metadata that the caller has deemed safe.
      def emit(level, event, fields)
        severity = level.to_s
        return unless LEVELS.key?(severity) && LEVELS[severity] >= LEVELS[@level]

        record = fields.dup
        record.delete(:level)
        record.delete(:event)
        record['level'] = severity
        record['event'] = event.to_s
        $stdout.write("#{JSON.generate(record)}\n")
      rescue StandardError
        nil
      end

      def report(exception, context)
        @reporter&.call(exception, context)
      rescue StandardError, ScriptError
        emit(:error, 'reporter_failed', {})
        nil
      end

      def query_values(route, decoded_pairs)
        allowed = @query[route] || []
        values = QueryValues.new(allowed)
        decoded_pairs.each do |key, value|
          break unless values.append(key, value)
        end
        values.result
      rescue StandardError
        {}
      end

      private

      def snapshot_query(query)
        raise ArgumentError, 'Query allowlist must be a Hash' unless query.is_a?(Hash)

        snapshot = {}
        query.each do |route, keys|
          validate_allowlist(route, keys)
          snapshot[route.dup.freeze] = keys.map { |key| key.dup.freeze }.freeze
        end
        snapshot.freeze
      end

      def validate_allowlist(route, keys)
        return if route.is_a?(String) && keys.is_a?(Array) && keys.all? { |key| key.is_a?(String) }

        raise ArgumentError, 'Query allowlist must map route strings to arrays of key strings'
      end
    end

    # Collects the allowed UTF-8 query values within the reporting limits.
    class QueryValues
      def initialize(allowed)
        @allowed = allowed
        @values = {}
        @remaining = Config::TOTAL_BYTES
      end

      def append(key, value)
        return true unless @allowed.include?(key)

        safe_key = key.dup.force_encoding('UTF-8')
        return true unless safe_key.valid_encoding?

        values = (@values[safe_key] ||= [])
        return true if values.size >= Config::MAX_VALUES
        return false if @remaining <= 0 || key.bytesize > @remaining

        values << bounded_value(key, value)
        true
      end

      def result
        result = {}
        @values.each do |key, values|
          result[key] = values.size == 1 ? values.first : values unless values.empty?
        end
        result
      end

      private

      def bounded_value(key, value)
        @remaining -= key.bytesize
        # Bound before scrubbing so even invalid input cannot expand without limit.
        limit = [Config::VALUE_BYTES, @remaining].min
        safe = value.byteslice(0, limit).dup.force_encoding('UTF-8').scrub('')
        @remaining -= safe.bytesize
        safe
      end
    end
  end
end
