require 'json'

module Facet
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

    class Config
      LEVELS = { 'debug' => 0, 'info' => 1, 'warn' => 2, 'error' => 3 }.freeze
      VALUE_BYTES = 256
      TOTAL_BYTES = 2048
      MAX_VALUES = 8

      def initialize(level: :info, reporter: nil, query: {})
        @level = level.to_s
        raise ArgumentError, 'Invalid reporting level' unless LEVELS.key?(@level)
        raise ArgumentError, 'Query allowlist must be a Hash' unless query.is_a?(Hash)

        @reporter = reporter
        @query = {}
        query.each do |route, keys|
          unless route.is_a?(String) && keys.is_a?(Array) && keys.all? { |key| key.is_a?(String) }
            raise ArgumentError, 'Query allowlist must map route strings to arrays of key strings'
          end

          @query[route.dup.freeze] = keys.map { |key| key.dup.freeze }.freeze
        end
        @query.freeze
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
        $stdout.write(JSON.generate(record) + "\n")
      rescue StandardError
        nil
      end

      def report(exception, context)
        @reporter.call(exception, context) if @reporter
      rescue StandardError, ScriptError
        emit(:error, 'reporter_failed', {})
        nil
      end

      def query_values(route, decoded_pairs)
        allowed = @query[route] || []
        result = {}
        counts = {}
        remaining = TOTAL_BYTES
        decoded_pairs.each do |key, value|
          next unless allowed.include?(key)

          safe_key = key.dup.force_encoding('UTF-8')
          next unless safe_key.valid_encoding?
          next if (counts[safe_key] || 0) >= MAX_VALUES
          break if remaining <= 0

          break if key.bytesize > remaining

          remaining -= key.bytesize

          # Bound before scrubbing so even invalid input cannot expand without limit.
          limit = [VALUE_BYTES, remaining].min
          safe = value.byteslice(0, limit).dup.force_encoding('UTF-8').scrub('')
          remaining -= safe.bytesize
          count = counts[safe_key] || 0
          if count == 0
            result[safe_key] = safe
          elsif count == 1
            result[safe_key] = [result[safe_key], safe]
          else
            result[safe_key] << safe
          end
          counts[safe_key] = count + 1
        end
        result
      rescue StandardError
        {}
      end
    end
  end
end
