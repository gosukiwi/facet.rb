# frozen_string_literal: true

require_relative '../rate_limit'

module Facet
  class RateLimit
    # Stores fixed-window rate limits shared by all application processes.
    class SQLStore
      def initialize(database, clock: -> { (Time.now.to_f * 1000).to_i })
        @db = database
        @clock = clock
      end

      def consume(policy, key, limit, window)
        prune(@clock.call)
        @db.transaction do
          lock_row(policy, key)
          decide(policy, key, limit, window)
        end
      end

      private

      def decide(policy, key, limit, window)
        row = @db.execute('SELECT count, expires_at FROM rate_limits WHERE policy = $1 AND key = $2',
                          [policy, key]).first
        now = @clock.call
        count, expiry = row.map(&:to_i)
        return (expiry - now + 999) / 1000 if expiry > now && count >= limit

        count, expiry = expiry <= now ? [1, now + (window * 1000)] : [count + 1, expiry]
        @db.execute('UPDATE rate_limits SET count = $1, expires_at = $2 WHERE policy = $3 AND key = $4',
                    [count, expiry, policy, key])
        nil
      end

      def lock_row(policy, key)
        # The conflicting upsert locks an existing row without changing its counter.
        @db.execute(<<~SQL, [policy, key])
          INSERT INTO rate_limits (policy, key, count, expires_at) VALUES ($1, $2, 0, 0)
          ON CONFLICT (policy, key) DO UPDATE SET count = rate_limits.count WHERE FALSE
        SQL
      end

      def prune(now)
        @db.execute(<<~SQL, [now])
          DELETE FROM rate_limits WHERE expires_at <= $1 AND (policy, key) IN (
            SELECT policy, key FROM rate_limits WHERE expires_at <= $1 ORDER BY expires_at LIMIT 100
          )
        SQL
      end
    end
  end
end
