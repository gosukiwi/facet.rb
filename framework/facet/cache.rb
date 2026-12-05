require "json"

module Facet
  module Cache
    class MemoryStore
      Entry = Struct.new(:payload, :expires_at, :bytes)
      MAX_KEY_BYTES = 1024
      MAX_NESTING = 100 # JSON generation and parsing share this default depth limit.
      private_constant :Entry, :MAX_KEY_BYTES, :MAX_NESTING

      def initialize(max_entries: 1000, max_bytes: 16 * 1024 * 1024, max_value_bytes: 256 * 1024)
        [max_entries, max_bytes, max_value_bytes].each do |limit|
          unless limit.is_a?(Integer) && limit > 0
            raise ArgumentError, "Cache capacity limits must be positive integers"
          end
        end

        @max_entries = max_entries
        @max_bytes = max_bytes
        @max_value_bytes = max_value_bytes
        @entries = {}
        @bytes = 0
        @lock = Mutex.new
      end

      def read(key)
        validate_key(key)
        payload = @lock.synchronize do
          entry = remove(key)
          if entry && entry.expires_at > monotonic_time
            insert(key, entry)
            entry.payload
          end
        end
        JSON.parse(payload) if payload
      end

      def write(key, value, expires_in:)
        validate_key(key)
        ttl = validate_ttl(expires_in)
        payload = encode(value)
        bytes = key.bytesize + payload.bytesize
        return false if payload.bytesize > @max_value_bytes || bytes > @max_bytes

        @lock.synchronize do
          now = monotonic_time
          remove(key)
          reclaim_expired(now) if full?(bytes)
          while full?(bytes)
            _, evicted = @entries.shift
            @bytes -= evicted.bytes
          end
          insert(key, Entry.new(payload, now + ttl, bytes))
        end
        true
      end

      def delete(key)
        validate_key(key)
        @lock.synchronize do
          entry = remove(key)
          !entry.nil? && entry.expires_at > monotonic_time
        end
      end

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

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def full?(bytes)
        @entries.size >= @max_entries || @bytes + bytes > @max_bytes
      end

      def reclaim_expired(now)
        @entries.delete_if do |_key, entry|
          expired = entry.expires_at <= now
          @bytes -= entry.bytes if expired
          expired
        end
      end

      def insert(key, entry)
        @entries[key.dup.freeze] = entry
        @bytes += entry.bytes
      end

      def remove(key)
        entry = @entries.delete(key)
        @bytes -= entry.bytes if entry
        entry
      end
    end
  end
end
