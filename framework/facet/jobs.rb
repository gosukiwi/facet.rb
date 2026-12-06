require 'json'
require_relative 'jobs/commands'
require_relative 'jobs/store'

module Facet
  module Jobs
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
        when Hash
          value.all? { |key, child| key.is_a?(String) && json_value?(child, depth + 1) }
        when Array
          value.all? { |child| json_value?(child, depth + 1) }
        when Float
          value.finite?
        when String, Integer, TrueClass, FalseClass, NilClass
          true
        else
          false
        end
      end
    end
  end
end
