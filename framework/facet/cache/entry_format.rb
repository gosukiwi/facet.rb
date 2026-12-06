# frozen_string_literal: false

require 'json'

module Facet
  module Cache
    # Validates cache keys, expiration, and values shared by both stores.
    module EntryFormat
      MAX_KEY_BYTES = 1024
      MAX_NESTING = 100 # JSON generation and parsing share this default depth limit.
      DEFAULT_MAX_VALUE_BYTES = 256 * 1024
      private_constant :MAX_KEY_BYTES, :MAX_NESTING

      private

      def validate_key(key)
        return if key.is_a?(String) && utf8_key?(key) &&
                  !key.empty? && key.bytesize <= MAX_KEY_BYTES && !key.include?("\0")

        raise ArgumentError, 'Cache keys must be nonempty UTF-8 strings of at most 1024 bytes without NUL'
      end

      def utf8_key?(key)
        (key.encoding == Encoding::UTF_8 || key.ascii_only?) && key.valid_encoding?
      end

      def validate_capacity(*limits)
        return if limits.all? { |limit| limit.is_a?(Integer) && limit.positive? }

        raise ArgumentError, 'Cache capacity limits must be positive integers'
      end

      def validate_ttl(expires_in)
        if expires_in.is_a?(Numeric) && expires_in.real?
          seconds = expires_in.to_f
          return seconds if seconds.finite? && seconds.positive?
        end
        raise ArgumentError, 'Cache expiration must be a positive finite number of seconds'
      end

      def encode(value)
        raise ArgumentError, 'Cache values cannot be nil' if value.nil?

        JSON.generate(json_value(value, 0))
      rescue JSON::GeneratorError, EncodingError => e
        raise ArgumentError, e.message
      end

      # Build plain values so caller-defined serializers cannot change the cached data.
      def json_value(value, depth)
        case value
        when String then String.new(value)
        when Float then finite_number(value)
        when Array, Hash then json_collection(value, depth)
        else json_scalar(value)
        end
      end

      def json_scalar(value)
        case value
        when Integer, TrueClass, FalseClass, NilClass then value
        else raise ArgumentError, 'Cache values must be JSON-compatible'
        end
      end

      def finite_number(value)
        raise ArgumentError, 'Cache numbers must be finite' unless value.finite?

        value
      end

      def json_collection(value, depth)
        raise ArgumentError, "Cache value nesting exceeds #{MAX_NESTING} levels" if depth >= MAX_NESTING

        if value.is_a?(Hash)
          json_object(value, depth + 1)
        else
          items = []
          value.each { |item| items << json_value(item, depth + 1) }
          items
        end
      end

      def json_object(value, child_depth)
        object = {}
        value.each_pair do |key, item|
          name = json_key(key)
          raise ArgumentError, 'Cache JSON objects must have unique UTF-8 keys' if object.key?(name)

          object[name] = json_value(item, child_depth)
        end
        object
      end

      def json_key(key)
        raise ArgumentError, 'Cache JSON objects must have string keys' unless key.is_a?(String)

        String.new(key).encode(Encoding::UTF_8)
      end
    end
  end
end
