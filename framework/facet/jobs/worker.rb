require "json"
require_relative "store"

module Facet
  module Jobs
    class Worker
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
          sleep(@poll_seconds) unless work_once || @stopping
        end
      end

      def work_once
        return false if @stopping
        claim = @store.claim(lease_ms: @lease_ms, stopping: -> { @stopping })
        return false unless claim
        return true if @store.expired?(claim)

        handler = @handlers[claim.name]
        unless handler
          @store.fail(claim, "Job handler is not registered", terminal: true)
          return true
        end

        payload = claim.arguments_json
        arguments = begin
          JSON.parse(payload) if payload.is_a?(String)
        rescue JSON::ParserError
          nil
        end
        unless arguments.is_a?(Hash)
          @store.fail(claim, "Job arguments are not a JSON object", terminal: true)
          return true
        end

        mutex = Mutex.new
        wake = ConditionVariable.new
        finished = false
        return true if @store.expired?(claim)

        renewal = Thread.new do
          loop do
            done = mutex.synchronize do
              wake.wait(mutex, @renew_seconds) unless finished
              finished
            end
            break if done || !@store.renew(claim, lease_ms: @lease_ms)
          end
        end
        failure = nil
        begin
          return true if @store.expired?(claim)

          handler.call(@operations, arguments)
        rescue StandardError => error
          failure = "Handler raised #{error.class}"
        ensure
          mutex.synchronize do
            finished = true
            wake.signal
          end
          renewal.join
        end

        if failure
          @store.fail(claim, failure)
        else
          @store.succeed(claim)
        end
        true
      end
    end
  end
end
