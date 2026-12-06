# frozen_string_literal: false

require 'json'
require_relative 'jobs/commands'
require_relative 'jobs/store'

module Facet
  module Jobs
    # Validates and enqueues registered application jobs.
    class Queue
      def initialize(database, handlers)
        @store = Store.new(database)
        @handlers = handlers
      end

      def enqueue(name, arguments, available_at: Time.now)
        unless name.is_a?(String) && @handlers.key?(name)
          raise ArgumentError, 'Job name must be registered in Application.jobs'
        end
        unless arguments.is_a?(Hash) && json_value?(arguments, 0)
          raise ArgumentError, 'Job arguments must be a JSON object with string keys'
        end

        @store.enqueue(name, JSON.generate(arguments), now: Jobs.now, available_at: (available_at.to_f * 1_000).to_i)
      end

      private

      def json_value?(value, depth)
        return false if depth > 100

        case value
        when Hash then json_object?(value, depth)
        when Array then value.all? { |child| json_value?(child, depth + 1) }
        when Float then value.finite?
        else json_scalar?(value)
        end
      end

      def json_object?(value, depth)
        value.all? { |key, child| key.is_a?(String) && json_value?(child, depth + 1) }
      end

      def json_scalar?(value)
        case value
        when String, Integer, TrueClass, FalseClass, NilClass then true
        else false
        end
      end
    end
  end
end
