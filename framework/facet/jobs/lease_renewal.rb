# frozen_string_literal: true

module Facet
  module Jobs
    # Extends one active lease until its handler signals completion.
    class LeaseRenewal
      BUSY_RETRY_SECONDS = 0.05

      def initialize(store, claim, lease_ms, interval)
        @store = store
        @claim = claim
        @lease_ms = lease_ms
        @interval = interval
        @mutex = Mutex.new
        @wake = ConditionVariable.new
        @finished = false
        @thread = Thread.new { renew }
      end

      def finish
        @mutex.synchronize do
          @finished = true
          @wake.signal
        end
        @thread.value
      end

      private

      def renew
        Thread.current.report_on_exception = false
        @deadline = @claim.lease_expires_at
        interval = @interval
        until wait_for_finish(interval)
          interval = renew_interval
          break unless interval
        end
        @deadline
      end

      def renew_interval
        @deadline = @store.renew(@claim, lease_ms: @lease_ms)
        @interval if @deadline
      rescue StandardError => e
        raise unless e.instance_of?(::SQLite3::BusyException)

        [@interval, BUSY_RETRY_SECONDS].min unless @store.expired?(@deadline)
      end

      def wait_for_finish(interval)
        @mutex.synchronize do
          @wake.wait(@mutex, interval) unless @finished
          @finished
        end
      end
    end
  end
end
