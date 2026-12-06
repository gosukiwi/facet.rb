# frozen_string_literal: true

module Facet
  # Builds the app dependencies used by each native command and handler.
  class Application
    # Holds the shared database connection and optional job queue.
    class Services
      attr_reader :database, :jobs

      def initialize(database, jobs)
        @database = database
        @jobs = jobs
      end
    end

    # Keeps the operations and session configuration for one handler slot.
    class HandlerSlot
      attr_reader :operations, :session_config, :rate_limit_store

      def initialize(operations, session_config, rate_limit_store = nil)
        @operations = operations
        @session_config = session_config
        @rate_limit_store = rate_limit_store
      end
    end

    attr_reader :jobs

    def initialize(operations:, database: nil, jobs: nil, session: nil, reporting: nil, rate_limit_store: nil) # rubocop:disable Metrics/ParameterLists
      raise ArgumentError, 'Jobs require an application database factory' if jobs && !database

      @database = database
      @jobs = jobs
      @session = session
      @rate_limit_store = rate_limit_store
      @reporting = reporting
      @operations = operations
    end

    def database(build, args)
      unless @database
        raise 'SQLite migrations require an application database factory. ' \
              'For PostgreSQL, run facet migrate with a PostgreSQL URL.'
      end

      @database.call(build, args)
    end

    def jobs_configured?
      !@database.nil? && !@jobs.nil?
    end

    def operations(build, args)
      @operations.call(services(build, args))
    end

    def handler_slot(build, args)
      shared = services(build, args)
      operations = @operations.call(shared)
      config = @session&.call(shared)
      HandlerSlot.new(operations, config, @rate_limit_store&.call(shared))
    end

    def reporting
      @reporting&.call
    end

    private

    def services(build, args)
      connection = @database ? database(build, args) : nil
      Services.new(connection, job_queue(connection))
    end

    def job_queue(connection)
      return unless @jobs
      raise 'Jobs require require "facet/jobs" in the application' unless defined?(Facet::Jobs::Queue)

      Facet::Jobs::Queue.new(connection, @jobs) if defined?(Facet::Jobs::Queue)
    end
  end
end
