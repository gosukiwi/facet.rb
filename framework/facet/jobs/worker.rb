require "json"
require_relative "store"
require_relative "../reporting"

module Facet
  module Jobs
    class Worker
      BUSY_RETRY_SECONDS = 0.05
      IDLE_SLEEP_SLICE_SECONDS = 0.05
      OUTCOME_LEVELS = {"succeeded" => :debug, "retry" => :warn, "failed" => :error}.freeze

      def initialize(store, handlers, operations, poll_seconds:, lease_seconds:, renew_seconds:)
        @store = store
        @handlers = handlers
        @operations = operations
        @poll_seconds = poll_seconds
        @lease_ms = (lease_seconds * 1_000).ceil
        @renew_seconds = renew_seconds
        @stopping = false
      end

      def stop
        @stopping = true
      end

      def run
        until @stopping
          wait_for_poll unless work_once || @stopping
        end
      end

      def work_once
        return false if @stopping
        claim = claim_next
        return false unless claim

        deadline = claim.lease_expires_at
        return true if @store.expired?(deadline)

        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        handler = @handlers[claim.name]
        unless handler
          reject(claim, deadline, started_at, "unknown_handler", "Job handler is not registered")
          return true
        end

        payload = claim.arguments_json
        arguments = begin
          JSON.parse(payload) if payload.is_a?(String)
        rescue JSON::ParserError
          nil
        end
        unless arguments.is_a?(Hash)
          reject(claim, deadline, started_at, "invalid_arguments", "Job arguments are not a JSON object")
          return true
        end

        mutex = Mutex.new
        wake = ConditionVariable.new
        finished = false
        return true if @store.expired?(deadline)

        renewal = Thread.new do
          Thread.current.report_on_exception = false
          renewed_until = claim.lease_expires_at
          interval = @renew_seconds
          loop do
            done = mutex.synchronize do
              wake.wait(mutex, interval) unless finished
              finished
            end
            break if done

            begin
              renewed_until = @store.renew(claim, lease_ms: @lease_ms)
              break unless renewed_until
              interval = @renew_seconds
            rescue StandardError => error
              raise unless sqlite_busy?(error)
              break if @store.expired?(renewed_until)
              interval = [@renew_seconds, BUSY_RETRY_SECONDS].min
            end
          end
          renewed_until
        end
        failure = nil
        begin
          return true if @store.expired?(deadline)

          begin
            handler.call(@operations, arguments)
          rescue StandardError, ScriptError => error
            failure = error
          end
        ensure
          mutex.synchronize do
            finished = true
            wake.signal
          end
          deadline = renewal.value
        end

        if failure
          summary = "Handler raised #{Reporting.exception_class(failure)}"
          outcome = acknowledge(deadline) { @store.fail(claim, summary) }
        else
          outcome = "succeeded" if acknowledge(deadline) { @store.succeed(claim) }
        end
        report_attempt(claim.id, claim.name, claim.attempt, outcome, started_at: started_at, error: failure) if outcome
        true
      end

      private

      def reject(claim, deadline, started_at, reason, summary)
        outcome = acknowledge(deadline) { @store.fail(claim, summary, terminal: true) }
        report_attempt(claim.id, claim.name, claim.attempt, outcome, started_at: started_at, reason: reason) if outcome
      end

      def report_attempt(id, name, attempt, outcome, started_at: nil, error: nil, reason: nil)
        duration = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000 if started_at
        fields = {"job_id" => id, "job_name" => name, "attempt" => attempt,
                  "outcome" => outcome, "duration_ms" => duration}
        fields["exception_class"] = Reporting.exception_class(error) if error
        fields["failure_reason"] = reason if reason
        reporting = Reporting.config
        reporting.emit(OUTCOME_LEVELS.fetch(outcome), "job", fields)
        reporting.report(error, fields.merge("event" => "job")) if outcome == "failed"
      end

      def claim_next
        on_recovery = ->(id, name, attempt, outcome) { report_attempt(id, name, attempt, outcome, reason: "lease_expired") }
        @store.claim(lease_ms: @lease_ms, stopping: -> { @stopping }, on_recovery: on_recovery)
      rescue StandardError => error
        raise unless sqlite_busy?(error)

        nil
      end

      def acknowledge(deadline)
        while deadline && !@store.expired?(deadline)
          begin
            return yield
          rescue StandardError => error
            raise unless sqlite_busy?(error)

            sleep BUSY_RETRY_SECONDS
          end
        end
        false
      end

      def sqlite_busy?(error)
        error.class.to_s == "SQLite3::BusyException"
      end

      def wait_for_poll
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @poll_seconds
        until @stopping
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0

          sleep [remaining, IDLE_SLEEP_SLICE_SECONDS].min
        end
      end
    end
  end
end
