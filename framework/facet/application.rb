module Facet
  class Application
    class Services
      attr_reader :database, :jobs

      def initialize(database, jobs)
        @database = database
        @jobs = jobs
      end
    end

    class HandlerSlot
      attr_reader :operations, :session_config

      def initialize(operations, session_config)
        @operations = operations
        @session_config = session_config
      end
    end

    attr_reader :jobs

    def initialize(operations:, database: nil, jobs: nil, session: nil, reporting: nil)
      raise ArgumentError, 'Jobs require an application database factory' if jobs && !database

      @database = database
      @jobs = jobs
      @session = session
      @reporting = reporting
      @operations = operations
    end

    def database(build, args)
      unless @database
        raise 'SQLite migrations require an application database factory. For PostgreSQL, run facet migrate with a PostgreSQL URL.'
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
      config = @session.call(shared) if @session
      HandlerSlot.new(operations, config)
    end

    def reporting
      @reporting.call if @reporting
    end

    private

    def services(build, args)
      connection = @database ? database(build, args) : nil
      queue = nil
      if @jobs
        raise 'Jobs require require "facet/jobs" in the application' unless defined?(Facet::Jobs::Queue)

        queue = Facet::Jobs::Queue.new(connection, @jobs) if defined?(Facet::Jobs::Queue)
      end
      Services.new(connection, queue)
    end
  end
end
