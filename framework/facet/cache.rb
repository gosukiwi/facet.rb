# frozen_string_literal: false

require_relative 'cache/entry_format'

module Facet
  module Cache
    # Stores cache entries in a bounded, process-local LRU cache.
    class MemoryStore
      Entry = Struct.new(:payload, :expires_at, :bytes)
      private_constant :Entry
      include EntryFormat

      def initialize(max_entries: 1000, max_bytes: 16 * 1024 * 1024, max_value_bytes: EntryFormat::DEFAULT_MAX_VALUE_BYTES)
        validate_capacity(max_entries, max_bytes, max_value_bytes)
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

        @lock.synchronize { store(key, payload, ttl, bytes) }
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

      def store(key, payload, ttl, bytes)
        now = monotonic_time
        remove(key)
        reclaim_expired(now) if full?(bytes)
        while full?(bytes)
          _, evicted = @entries.shift
          @bytes -= evicted.bytes
        end
        insert(key, Entry.new(payload, now + ttl, bytes))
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
