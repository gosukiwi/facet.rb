# frozen_string_literal: true

require 'json'
require_relative 'lease_store'

module Facet
  # Runs and manages application jobs stored in the configured database.
  module Jobs
    def self.now
      (Time.now.to_f * 1_000).to_i
    end

    def self.sqlite_busy?(error)
      defined?(::SQLite3::BusyException) && error.instance_of?(::SQLite3::BusyException)
    end

    # Persists queued jobs and manages claims across worker processes.
    class Store
      # Carries a claimed job and the lease that identifies its worker.
      class Claim
        attr_reader :id, :name, :arguments_json, :attempt, :token, :lease_expires_at

        def initialize(id, row, token, lease_expires_at)
          @id = id
          @name = row[0]
          @arguments_json = row[1]
          @attempt = row[2].to_i
          @token = token
          @lease_expires_at = lease_expires_at
        end

        def arguments
          payload = arguments_json
          JSON.parse(payload) if payload.is_a?(String)
        rescue JSON::ParserError
          nil
        end
      end

      def initialize(database, clock: nil)
        raise 'SQL jobs require a database connection' unless database

        @db = database
        @leases = LeaseStore.new(database, clock)
      end

      def enqueue(name, values_json, now:, available_at:)
        @db.execute(<<~SQL, [name, values_json, now, available_at]).first[0].to_i
          INSERT INTO facet_jobs (name, arguments_json, enqueued_at, available_at, status)
          VALUES ($1, $2, $3, $4, 'queued')
          RETURNING id
        SQL
      end

      def claim(lease_ms:, now: nil, stopping: nil, on_recovery: nil)
        @leases.claim(lease_ms, now, stopping, on_recovery)
      end

      def expired?(deadline)
        @leases.expired?(deadline)
      end

      def renew(claim, lease_ms:, now: nil)
        @leases.renew(claim, lease_ms, now)
      end

      def succeed(claim, now: nil)
        @leases.succeed(claim, now)
      end

      def fail(claim, message, now: nil, terminal: false)
        @leases.fail(claim, message, now, terminal)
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
        summaries(rows)
      end

      def prune(now:, succeeded_ms:, failed_ms:, batch_size:)
        prune_expired(now - succeeded_ms, now - failed_ms, batch_size)
      end

      private

      def summaries(rows)
        rows.map do |row|
          { 'id' => row[0].to_i, 'name' => row[1], 'status' => row[2], 'attempt' => row[3].to_i,
            'enqueued_at' => row[4].to_i, 'finished_at' => row[5].to_i, 'last_error' => row[6] }
        end
      end

      def prune_expired(succeeded_before, failed_before, batch_size)
        @db.execute(<<~SQL, [succeeded_before, failed_before, batch_size]).length
          DELETE FROM facet_jobs
          WHERE id IN (
            SELECT id FROM (
              SELECT id, finished_at FROM facet_jobs WHERE status = 'succeeded' AND finished_at < $1
              UNION ALL
              SELECT id, finished_at FROM facet_jobs WHERE status = 'failed' AND finished_at < $2
            ) AS expired ORDER BY finished_at, id LIMIT $3
          ) RETURNING id
        SQL
      end
    end
  end
end
