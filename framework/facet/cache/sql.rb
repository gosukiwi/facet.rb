# frozen_string_literal: false

require_relative 'entry_format'

module Facet
  module Cache
    # Shares expiring cache entries across workers through a SQL database.
    class SQLStore
      include EntryFormat

      MAX_SQL_LIMIT = (2**63) - 1
      private_constant :MAX_SQL_LIMIT

      def initialize(database, dialect:, max_value_bytes: EntryFormat::DEFAULT_MAX_VALUE_BYTES)
        @now = database_clock(dialect)
        validate_capacity(max_value_bytes)

        @database = database
        @max_value_bytes = max_value_bytes
      end

      def read(key)
        row = @database.execute(<<~SQL, [text_key(key)]).first
          SELECT payload FROM facet_cache_entries
          WHERE cache_key = $1 AND expires_at > #{@now}
        SQL
        JSON.parse(row[0]) if row
      end

      def write(key, value, expires_in:)
        key = text_key(key)
        ttl = validate_ttl(expires_in)
        payload = encode(value)
        return false if payload.bytesize > @max_value_bytes

        save([key, payload, ttl])
        true
      end

      def delete(key)
        !@database.execute(<<~SQL, [text_key(key)]).empty?
          DELETE FROM facet_cache_entries
          WHERE cache_key = $1 AND expires_at > #{@now}
          RETURNING cache_key
        SQL
      end

      def prune(limit: 1000)
        unless limit.is_a?(Integer) && limit.positive?
          raise ArgumentError, 'Cache prune limit must be a positive integer'
        end

        prune_expired([limit, MAX_SQL_LIMIT].min)
      end

      private

      def prune_expired(limit)
        # Recheck expiry on the target row in case a PostgreSQL writer replaces it.
        @database.execute(<<~SQL, [limit]).length
          DELETE FROM facet_cache_entries
          WHERE expires_at <= #{@now} AND cache_key IN (
            SELECT cache_key FROM facet_cache_entries
            WHERE expires_at <= #{@now}
            ORDER BY expires_at, cache_key
            LIMIT $1
          )
          RETURNING cache_key
        SQL
      end

      def save(params)
        @database.execute(<<~SQL, params)
          INSERT INTO facet_cache_entries (cache_key, payload, expires_at)
          VALUES ($1, $2, #{@now} + $3)
          ON CONFLICT (cache_key) DO UPDATE
          SET payload = EXCLUDED.payload, expires_at = EXCLUDED.expires_at
        SQL
      end

      def database_clock(dialect)
        case dialect
        when :sqlite
          "((julianday('now') - 2440587.5) * 86400.0)"
        when :postgresql
          'EXTRACT(EPOCH FROM statement_timestamp())::double precision'
        else
          raise ArgumentError, 'Cache dialect must be :sqlite or :postgresql'
        end
      end

      def text_key(key)
        validate_key(key)
        key.encode(Encoding::UTF_8)
      end
    end
  end
end
