# frozen_string_literal: true

require 'securerandom'
require_relative 'lease_failures'

module Facet
  module Jobs
    # Manages atomic job state changes for the current lease owner.
    class LeaseStore
      def initialize(database, clock)
        @db = database
        @clock = clock
        @failures = LeaseFailures.new(database)
      end

      def claim(lease_ms, now, stopping, on_recovery)
        @failures.recover(timestamp(now), stopping, on_recovery)
        loop do
          return nil if stopping&.call

          candidate = next_candidate(timestamp(now))
          return nil unless candidate

          claimed = claim_candidate(candidate[0].to_i, lease_ms, now, stopping)
          return claimed if claimed
        end
      end

      def expired?(deadline)
        deadline <= timestamp(nil)
      end

      def renew(claim, lease_ms, now)
        with_lock(claim.id, claim.token) do
          current = timestamp(now)
          deadline = current + lease_ms
          rows = @db.execute(<<~SQL, [deadline, claim.id, claim.token, current])
            UPDATE facet_jobs SET lease_expires_at = $1
            WHERE id = $2 AND token = $3 AND status = 'running' AND lease_expires_at > $4
            RETURNING id
          SQL
          deadline unless rows.empty?
        end
      end

      def succeed(claim, now)
        with_lock(claim.id, claim.token) do
          current = timestamp(now)
          !@db.execute(<<~SQL, [current, claim.id, claim.token, current]).empty?
            UPDATE facet_jobs
            SET status = 'succeeded', finished_at = $1, arguments_json = NULL, token = NULL, lease_expires_at = NULL
            WHERE id = $2 AND token = $3 AND status = 'running' AND lease_expires_at > $4
            RETURNING id
          SQL
        end
      end

      def fail(claim, message, now, terminal)
        summary = @failures.summarize(message)
        with_lock(claim.id, claim.token) do
          @failures.record(claim, summary, timestamp(now), terminal: terminal)
        end
      end

      private

      def next_candidate(now)
        @db.execute(<<~SQL, [now]).first
          SELECT id FROM facet_jobs
          WHERE status = 'queued' AND available_at <= $1
          ORDER BY available_at, id LIMIT 1
        SQL
      end

      def claim_candidate(id, lease_ms, now, stopping)
        token = SecureRandom.hex(16)
        with_lock(id, stopping: stopping) do
          save_claim(id, token, timestamp(now), lease_ms) unless stopping&.call
        end
      end

      def save_claim(id, token, current, lease_ms)
        deadline = current + lease_ms
        row = @db.execute(<<~SQL, [token, deadline, id, current]).first
          UPDATE facet_jobs
          SET status = 'running', attempt = attempt + 1, token = $1, lease_expires_at = $2
          WHERE id = $3 AND status = 'queued' AND available_at <= $4
          RETURNING name, arguments_json, attempt
        SQL
        Store::Claim.new(id, row, token, deadline) if row
      end

      def timestamp(fixed_time)
        return fixed_time if fixed_time
        return @clock.call if @clock

        Jobs.now
      end

      def with_lock(id, token = nil, stopping: nil)
        @db.execute('BEGIN', [])
        in_transaction = true
        acquire_lock(id, token)
        result = yield
        return nil if result && stopping&.call

        @db.execute('COMMIT', [])
        in_transaction = false
        result
      ensure
        @db.execute('ROLLBACK', []) if in_transaction
      end

      def acquire_lock(id, token)
        # Acquire the SQLite writer lock or PostgreSQL row lock before reading the clock.
        if token
          @db.execute("UPDATE facet_jobs SET token = token WHERE id = $1 AND token = $2 AND status = 'running'",
                      [id, token])
        else
          @db.execute("UPDATE facet_jobs SET token = token WHERE id = $1 AND status = 'queued'", [id])
        end
      end
    end
  end
end
