require "json"
require_relative "store"

module Facet
  module Jobs
    class Worker
      BUSY_RETRY_SECONDS = 0.05
      IDLE_SLEEP_SLICE_SECONDS = 0.05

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

        handler = @handlers[claim.name]
        unless handler
          acknowledge(deadline) { @store.fail(claim, "Job handler is not registered", terminal: true) }
          return true
        end

        payload = claim.arguments_json
        arguments = begin
          JSON.parse(payload) if payload.is_a?(String)
        rescue JSON::ParserError
          nil
        end
        unless arguments.is_a?(Hash)
          acknowledge(deadline) { @store.fail(claim, "Job arguments are not a JSON object", terminal: true) }
          return true
        end

        mutex = Mutex.new
        wake = ConditionVariable.new
        finished = false
        return true if @store.expired?(deadline)

        renewal = Thread.new do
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

          handler.call(@operations, arguments)
        rescue StandardError => error
          failure = "Handler raised #{error.class}"
        ensure
          mutex.synchronize do
            finished = true
            wake.signal
          end
          deadline = renewal.value
        end

        acknowledge(deadline) do
          if failure
            @store.fail(claim, failure)
          else
            @store.succeed(claim)
          end
        end
        true
      end

      private

      def claim_next
        @store.claim(lease_ms: @lease_ms, stopping: -> { @stopping })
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
