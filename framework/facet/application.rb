module Facet
  class Application
    class Services
      attr_reader :database, :jobs

      def initialize(database, jobs)
        @database = database
        @jobs = jobs
      end
    end

    attr_reader :jobs

    def initialize(database: nil, jobs: nil, session: nil, reporting: nil, operations:)
      raise ArgumentError, "Jobs require an application database factory" if jobs && !database
      @database = database
      @jobs = jobs
      @session = session
      @reporting = reporting
      @operations = operations
    end

    def database(build, args)
      raise "SQLite migrations require an application database factory. For PostgreSQL, run facet migrate with a PostgreSQL URL." unless @database
      @database.call(build, args)
    end

    def jobs_configured?
      !@database.nil? && !@jobs.nil?
    end

    def operations(build, args)
      connection = @database ? database(build, args) : nil
      queue = nil
      if @jobs
        raise 'Jobs require require "facet/jobs" in the application' unless defined?(Facet::Jobs::Queue)
        queue = Facet::Jobs::Queue.new(connection, @jobs) if defined?(Facet::Jobs::Queue)
      end
      @operations.call(Services.new(connection, queue))
    end

    def session_config(operations)
      @session.call(operations) if @session
    end

    def reporting
      @reporting.call if @reporting
    end
  end
end
