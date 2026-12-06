require 'securerandom'

module Facet
  module Jobs
    def self.now
      (Time.now.to_f * 1_000).to_i
    end

    class Store
      RETRY_DELAYS_MS = [10_000, 20_000, 40_000, 80_000].freeze
      MAX_ERROR_BYTES = 512

      class Claim
        attr_reader :id, :name, :arguments_json, :attempt, :token, :lease_expires_at

        def initialize(id, name, arguments_json, attempt, token, lease_expires_at)
          @id = id
          @name = name
          @arguments_json = arguments_json
          @attempt = attempt
          @token = token
          @lease_expires_at = lease_expires_at
        end
      end

      def initialize(database, clock: nil)
        raise 'SQL jobs require a database connection' unless database

        @db = database
        @clock = clock
      end

      def enqueue(name, values_json, now:, available_at:)
        @db.execute(<<~SQL, [name, values_json, now, available_at]).first[0].to_i
          INSERT INTO facet_jobs (name, arguments_json, enqueued_at, available_at, status)
          VALUES ($1, $2, $3, $4, 'queued')
          RETURNING id
        SQL
      end

      def claim(lease_ms:, now: nil, stopping: nil, on_recovery: nil)
        recover_expired(timestamp(now), stopping, on_recovery)

        loop do
          return nil if stopping && stopping.call

          candidate = @db.execute(<<~SQL, [timestamp(now)]).first
            SELECT id FROM facet_jobs
            WHERE status = 'queued' AND available_at <= $1
            ORDER BY available_at, id
            LIMIT 1
          SQL
          return nil unless candidate

          id = candidate[0].to_i
          token = SecureRandom.hex(16)
          claimed = with_lock(id, stopping: stopping) do
            unless stopping && stopping.call
              current = timestamp(now)
              deadline = current + lease_ms
              row = @db.execute(<<~SQL, [token, deadline, id, current]).first
                UPDATE facet_jobs
                SET status = 'running', attempt = attempt + 1, token = $1, lease_expires_at = $2
                WHERE id = $3 AND status = 'queued' AND available_at <= $4
                RETURNING name, arguments_json, attempt
              SQL
              Claim.new(id, row[0], row[1], row[2].to_i, token, deadline) if row
            end
          end
          return claimed if claimed
        end
      end

      def expired?(deadline)
        deadline <= timestamp(nil)
      end

      def renew(claim, lease_ms:, now: nil)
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

      def succeed(claim, now: nil)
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

      def fail(claim, message, now: nil, terminal: false)
        summary = message.to_s.dup.force_encoding('UTF-8').scrub('?').gsub(/[[:cntrl:]\u2028\u2029]/, ' ')
        summary = summary.byteslice(0, MAX_ERROR_BYTES).scrub('')
        with_lock(claim.id, claim.token) do
          record_failure(claim.id, claim.token, claim.attempt, summary, now: timestamp(now), terminal: terminal,
                                                                        expired: false)
        end
      end

      def list(failed_only:, limit:)
        status_filter = failed_only ? "status = 'failed'" : "status = 'succeeded' OR status = 'failed'"
        rows = @db.execute(<<~SQL, [limit])
          SELECT id, name, status, attempt, enqueued_at, finished_at, last_error
          FROM facet_jobs
          WHERE #{status_filter}
          ORDER BY finished_at DESC, id DESC
          LIMIT $1
        SQL
        rows.map do |row|
          { 'id' => row[0].to_i, 'name' => row[1], 'status' => row[2], 'attempt' => row[3].to_i,
            'enqueued_at' => row[4].to_i, 'finished_at' => row[5].to_i, 'last_error' => row[6] }
        end
      end

      def prune(now:, succeeded_ms:, failed_ms:, batch_size:)
        @db.execute(<<~SQL, [now - succeeded_ms, now - failed_ms, batch_size]).length
          DELETE FROM facet_jobs
          WHERE id IN (
            SELECT id FROM (
              SELECT id, finished_at FROM facet_jobs WHERE status = 'succeeded' AND finished_at < $1
              UNION ALL
              SELECT id, finished_at FROM facet_jobs WHERE status = 'failed' AND finished_at < $2
            ) AS expired
            ORDER BY finished_at, id
            LIMIT $3
          )
          RETURNING id
        SQL
      end

      private

      def timestamp(fixed_time)
        return fixed_time if fixed_time
        return @clock.call if @clock

        Jobs.now
      end

      def with_lock(id, token = nil, stopping: nil)
        @db.execute('BEGIN', [])
        committed = false
        begin
          # Acquire the SQLite writer lock or PostgreSQL row lock before reading the clock.
          if token
            @db.execute("UPDATE facet_jobs SET token = token WHERE id = $1 AND token = $2 AND status = 'running'",
                        [id, token])
          else
            @db.execute("UPDATE facet_jobs SET token = token WHERE id = $1 AND status = 'queued'", [id])
          end
          result = yield
          return nil if result && stopping && stopping.call

          @db.execute('COMMIT', [])
          committed = true
          result
        ensure
          @db.execute('ROLLBACK', []) unless committed
        end
      end

      def recover_expired(now, stopping, on_recovery)
        loop do
          return if stopping && stopping.call

          row = @db.execute(<<~SQL, [now]).first
            SELECT id, token, attempt, lease_expires_at, name FROM facet_jobs
            WHERE status = 'running' AND lease_expires_at <= $1
            ORDER BY lease_expires_at, id
            LIMIT 1
          SQL
          return unless row

          id = row[0].to_i
          attempt = row[2].to_i
          outcome = record_failure(id, row[1], attempt, 'Job lease expired', now: row[3].to_i, terminal: false,
                                                                             expired: true)
          on_recovery.call(id, row[4], attempt, outcome) if outcome && on_recovery
        end
      end

      def record_failure(id, token, attempt, summary, now:, terminal:, expired:)
        # A recovery must match the deadline it observed, even if the token survived a concurrent renewal.
        lease_test = expired ? '=' : '>'
        delay = RETRY_DELAYS_MS[attempt - 1]
        if terminal || !delay
          rows = @db.execute(<<~SQL, [now, summary, id, token, now])
            UPDATE facet_jobs
            SET status = 'failed', finished_at = $1, last_error = $2,
                arguments_json = NULL, token = NULL, lease_expires_at = NULL
            WHERE id = $3 AND token = $4 AND status = 'running' AND lease_expires_at #{lease_test} $5
            RETURNING id
          SQL
          'failed' unless rows.empty?
        else
          rows = @db.execute(<<~SQL, [now + delay, summary, id, token, now])
            UPDATE facet_jobs
            SET status = 'queued', available_at = $1, last_error = $2, token = NULL, lease_expires_at = NULL
            WHERE id = $3 AND token = $4 AND status = 'running' AND lease_expires_at #{lease_test} $5
            RETURNING id
          SQL
          'retry' unless rows.empty?
        end
      end
    end
  end
end
