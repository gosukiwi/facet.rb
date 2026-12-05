require "securerandom"

module Facet
  module Jobs
    class Store
      RETRY_DELAYS_MS = [10_000, 20_000, 40_000, 80_000].freeze
      MAX_ERROR_BYTES = 512

      class Claim
        attr_reader :id, :name, :arguments_json, :attempt, :token

        def initialize(id, name, arguments_json, attempt, token)
          @id = id
          @name = name
          @arguments_json = arguments_json
          @attempt = attempt
          @token = token
        end
      end

      def initialize(database)
        @db = database
      end

      def enqueue(name, values_json, now:, available_at:)
        @db.execute(<<~SQL, [name, values_json, now, available_at]).first[0].to_i
          INSERT INTO facet_jobs (name, arguments_json, enqueued_at, available_at, status)
          VALUES ($1, $2, $3, $4, 'queued')
          RETURNING id
        SQL
      end

      def claim(now:, lease_ms:)
        recover_expired(now)

        loop do
          candidate = @db.execute(<<~SQL, [now]).first
            SELECT id FROM facet_jobs
            WHERE status = 'queued' AND available_at <= $1
            ORDER BY available_at, id
            LIMIT 1
          SQL
          return nil unless candidate

          token = SecureRandom.hex(16)
          row = @db.execute(<<~SQL, [token, now + lease_ms, candidate[0], now]).first
            UPDATE facet_jobs
            SET status = 'running', attempt = attempt + 1, token = $1, lease_expires_at = $2
            WHERE id = $3 AND status = 'queued' AND available_at <= $4
            RETURNING id, name, arguments_json, attempt
          SQL
          return Claim.new(row[0].to_i, row[1], row[2], row[3].to_i, token) if row
        end
      end

      def renew(claim, now:, lease_ms:)
        !@db.execute(<<~SQL, [now + lease_ms, claim.id, claim.token, now]).empty?
          UPDATE facet_jobs SET lease_expires_at = $1
          WHERE id = $2 AND token = $3 AND status = 'running' AND lease_expires_at > $4
          RETURNING id
        SQL
      end

      def succeed(claim, now:)
        !@db.execute(<<~SQL, [now, claim.id, claim.token, now]).empty?
          UPDATE facet_jobs
          SET status = 'succeeded', finished_at = $1, arguments_json = NULL, token = NULL, lease_expires_at = NULL
          WHERE id = $2 AND token = $3 AND status = 'running' AND lease_expires_at > $4
          RETURNING id
        SQL
      end

      def fail(claim, message, now:, terminal: false)
        summary = message.to_s.dup.force_encoding("UTF-8").scrub("?").gsub(/[[:cntrl:]\u2028\u2029]/, " ")
        summary = summary.byteslice(0, MAX_ERROR_BYTES).scrub("")
        record_failure(claim.id, claim.token, claim.attempt, summary, now: now, terminal: terminal, expired: false)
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
          {"id" => row[0].to_i, "name" => row[1], "status" => row[2], "attempt" => row[3].to_i,
           "enqueued_at" => row[4].to_i, "finished_at" => row[5].to_i, "last_error" => row[6]}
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

      def recover_expired(now)
        loop do
          row = @db.execute(<<~SQL, [now]).first
            SELECT id, token, attempt, lease_expires_at FROM facet_jobs
            WHERE status = 'running' AND lease_expires_at <= $1
            ORDER BY lease_expires_at, id
            LIMIT 1
          SQL
          return unless row

          record_failure(row[0], row[1], row[2].to_i, "Job lease expired", now: row[3].to_i, terminal: false, expired: true)
        end
      end

      def record_failure(id, token, attempt, summary, now:, terminal:, expired:)
        # A recovery must match the deadline it observed, even if the token survived a concurrent renewal.
        lease_test = expired ? "=" : ">"
        delay = RETRY_DELAYS_MS[attempt - 1]
        if terminal || !delay
          !@db.execute(<<~SQL, [now, summary, id, token, now]).empty?
            UPDATE facet_jobs
            SET status = 'failed', finished_at = $1, last_error = $2,
                arguments_json = NULL, token = NULL, lease_expires_at = NULL
            WHERE id = $3 AND token = $4 AND status = 'running' AND lease_expires_at #{lease_test} $5
            RETURNING id
          SQL
        else
          !@db.execute(<<~SQL, [now + delay, summary, id, token, now]).empty?
            UPDATE facet_jobs
            SET status = 'queued', available_at = $1, last_error = $2, token = NULL, lease_expires_at = NULL
            WHERE id = $3 AND token = $4 AND status = 'running' AND lease_expires_at #{lease_test} $5
            RETURNING id
          SQL
        end
      end
    end
  end
end
