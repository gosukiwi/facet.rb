# frozen_string_literal: false

require 'json'
require_relative 'store'
require_relative 'lease_renewal'
require_relative 'attempt_report'
require_relative '../reporting'

module Facet
  module Jobs
    # Claims and runs jobs while maintaining ownership of the active lease.
    class Worker
      BUSY_RETRY_SECONDS = 0.05
      IDLE_SLEEP_SLICE_SECONDS = 0.05

      def initialize(store, handlers, operations, timing)
        @store = store
        @handlers = handlers
        @operations = operations
        @poll_seconds = timing.fetch(:poll_seconds)
        @lease_ms = (timing.fetch(:lease_seconds) * 1_000).ceil
        @renew_seconds = timing.fetch(:renew_seconds)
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

        run_claim(claim) unless @store.expired?(claim.lease_expires_at)
        true
      end

      private

      def run_claim(claim)
        report = AttemptReport.new(claim.id, claim.name, claim.attempt)
        report.start
        handler = @handlers[claim.name]
        return reject(claim, report, 'unknown_handler', 'Job handler is not registered') unless handler

        arguments = claim.arguments
        unless arguments.is_a?(Hash)
          return reject(claim, report, 'invalid_arguments', 'Job arguments are not a JSON object')
        end

        execute(claim, report, handler, arguments)
      end

      def execute(claim, report, handler, arguments)
        return if @store.expired?(claim.lease_expires_at)

        renewal = LeaseRenewal.new(@store, claim, @lease_ms, @renew_seconds)
        begin
          return if @store.expired?(claim.lease_expires_at)

          failure = call_handler(handler, arguments)
        ensure
          deadline = renewal.finish
        end
        acknowledge_result(claim, report, deadline, failure)
      end

      def call_handler(handler, arguments)
        handler.call(@operations, arguments)
        nil
      rescue StandardError, ScriptError => e
        e
      end

      def acknowledge_result(claim, report, deadline, failure)
        if failure
          summary = "Handler raised #{Reporting.exception_class(failure)}"
          outcome = acknowledge(deadline) { @store.fail(claim, summary) }
        elsif acknowledge(deadline) { @store.succeed(claim) }
          outcome = 'succeeded'
        end
        report.emit(outcome, error: failure) if outcome
      end

      def reject(claim, report, reason, summary)
        outcome = acknowledge(claim.lease_expires_at) { @store.fail(claim, summary, terminal: true) }
        report.emit(outcome, reason: reason) if outcome
      end

      def claim_next
        on_recovery = lambda { |id, name, attempt, outcome|
          AttemptReport.new(id, name, attempt).emit(outcome, reason: 'lease_expired')
        }
        @store.claim(lease_ms: @lease_ms, stopping: -> { @stopping }, on_recovery: on_recovery)
      rescue StandardError => e
        raise unless sqlite_busy?(e)

        nil
      end

      def acknowledge(deadline)
        while deadline && !@store.expired?(deadline)
          begin
            return yield
          rescue StandardError => e
            raise unless sqlite_busy?(e)

            sleep BUSY_RETRY_SECONDS
          end
        end
        false
      end

      def sqlite_busy?(error)
        error.instance_of?(::SQLite3::BusyException)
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
