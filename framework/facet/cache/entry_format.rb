require "json"

module Facet
  module Cache
    module EntryFormat
      MAX_KEY_BYTES = 1024
      MAX_NESTING = 100 # JSON generation and parsing share this default depth limit.
      DEFAULT_MAX_VALUE_BYTES = 256 * 1024
      private_constant :MAX_KEY_BYTES, :MAX_NESTING

      private

      def validate_key(key)
        unless key.is_a?(String) && (key.encoding == Encoding::UTF_8 || key.ascii_only?) &&
               key.valid_encoding? && !key.empty? && key.bytesize <= MAX_KEY_BYTES && !key.include?("\0")
          raise ArgumentError, "Cache keys must be nonempty UTF-8 strings of at most 1024 bytes without NUL"
        end
      end

      def validate_ttl(expires_in)
        if expires_in.is_a?(Numeric) && expires_in.real?
          seconds = expires_in.to_f
          return seconds if seconds.finite? && seconds > 0
        end
        raise ArgumentError, "Cache expiration must be a positive finite number of seconds"
      end

      def encode(value)
        raise ArgumentError, "Cache values cannot be nil" if value.nil?

        JSON.generate(json_value(value, 0))
      rescue JSON::GeneratorError, EncodingError => error
        raise ArgumentError, error.message
      end

      # Build plain values so caller-defined serializers cannot change the cached data.
      def json_value(value, depth)
        case value
        when String
          String.new(value)
        when Integer, TrueClass, FalseClass, NilClass
          value
        when Float
          raise ArgumentError, "Cache numbers must be finite" unless value.finite?

          value
        when Array
          raise ArgumentError, "Cache value nesting exceeds #{MAX_NESTING} levels" if depth >= MAX_NESTING

          items = []
          value.each { |item| items << json_value(item, depth + 1) }
          items
        when Hash
          raise ArgumentError, "Cache value nesting exceeds #{MAX_NESTING} levels" if depth >= MAX_NESTING

          object = {}
          value.each_pair do |key, item|
            raise ArgumentError, "Cache JSON objects must have string keys" unless key.is_a?(String)

            name = String.new(key).encode(Encoding::UTF_8)
            raise ArgumentError, "Cache JSON objects must have unique UTF-8 keys" if object.key?(name)

            object[name] = json_value(item, depth + 1)
          end
          object
        else
          raise ArgumentError, "Cache values must be JSON-compatible"
        end
      end
    end
  end
end
