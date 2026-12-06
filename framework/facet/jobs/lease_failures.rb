# frozen_string_literal: true

module Facet
  module Jobs
    # Retries or finishes unsuccessful jobs while respecting the active lease.
    class LeaseFailures
      RETRY_DELAYS_MS = [10_000, 20_000, 40_000, 80_000].freeze
      MAX_ERROR_BYTES = 512

      def initialize(database)
        @db = database
      end

      def summarize(message)
        summary = message.to_s.dup.force_encoding('UTF-8').scrub('?').gsub(/[[:cntrl:]\u2028\u2029]/, ' ')
        summary.byteslice(0, MAX_ERROR_BYTES).scrub('')
      end

      def recover(now, stopping, on_recovery)
        loop do
          return if stopping&.call

          row = next_expired(now)
          return unless row

          recover_row(row, on_recovery)
        end
      end

      def record(claim, summary, now, terminal: false, expired: false)
        # Recovery must match the observed deadline, even if a renewal kept the token.
        lease_test = expired ? '=' : '>'
        delay = RETRY_DELAYS_MS[claim.attempt - 1]
        params = [now, summary, claim.id, claim.token, now]
        return record_terminal(params, lease_test) if terminal || delay.nil?

        params[0] += delay
        record_retry(params, lease_test)
      end

      private

      def next_expired(now)
        @db.execute(<<~SQL, [now]).first
          SELECT id, token, attempt, lease_expires_at, name FROM facet_jobs
          WHERE status = 'running' AND lease_expires_at <= $1
          ORDER BY lease_expires_at, id LIMIT 1
        SQL
      end

      def recover_row(row, on_recovery)
        claim = Store::Claim.new(row[0].to_i, [row[4], nil, row[2]], row[1], row[3].to_i)
        outcome = record(claim, 'Job lease expired', claim.lease_expires_at, expired: true)
        on_recovery&.call(claim.id, claim.name, claim.attempt, outcome) if outcome
      end

      def record_terminal(params, lease_test)
        rows = @db.execute(<<~SQL, params)
          UPDATE facet_jobs
          SET status = 'failed', finished_at = $1, last_error = $2,
              arguments_json = NULL, token = NULL, lease_expires_at = NULL
          WHERE id = $3 AND token = $4 AND status = 'running' AND lease_expires_at #{lease_test} $5
          RETURNING id
        SQL
        'failed' unless rows.empty?
      end

      def record_retry(params, lease_test)
        rows = @db.execute(<<~SQL, params)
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
