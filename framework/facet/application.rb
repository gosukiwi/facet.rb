# frozen_string_literal: true

require_relative 'database'
require_relative 'cache'
require_relative 'cache/sql'

module Facet
  # Builds the app dependencies used by each native command and handler.
  class Application
    # Holds the shared database connection and optional job queue.
    class Services
      attr_reader :database, :jobs, :cache, :mailer

      def initialize(database:, jobs:, cache:, mailer:)
        @database = database
        @jobs = jobs
        @cache = cache
        @mailer = mailer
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

    def initialize(operations:, database: nil, jobs: nil, session: nil, reporting: nil, rate_limit_store: nil,
                   sqlite_synchronous_key: 'FACET_SQLITE_SYNCHRONOUS', cache: nil, mailer: nil) # rubocop:disable Metrics/ParameterLists
      @database = database
      @sqlite_synchronous_key = sqlite_synchronous_key
      @jobs = jobs
      @session = session
      @rate_limit_store = rate_limit_store
      @reporting = reporting
      @operations = operations
      @cache = cache == :memory ? Facet::Cache::MemoryStore.new : cache
      @mailer = mailer
    end

    def database(build, args)
      return @database.call(build, args) if @database

      Facet::Database.from_env(sqlite_synchronous_key: @sqlite_synchronous_key)
    end

    def migration_database(build, args)
      selected = ENV['FACET_DATABASE']
      reject_native_postgres(selected || args.first)
      if @database
        return @database.call(build, selected.nil? || args.empty? ? args : [selected] + args.drop(1))
      end
      return database(build, args) unless selected.nil? && args.first

      values = { 'FACET_DATABASE' => args.first, @sqlite_synchronous_key => ENV.fetch(@sqlite_synchronous_key, 'FULL') }
      Facet::Database.from_env(environment: Facet::Environment.new(values),
                               sqlite_synchronous_key: @sqlite_synchronous_key)
    end

    def jobs_configured?
      !@jobs.nil?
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

    def reject_native_postgres(location)
      return unless location&.start_with?('postgres://', 'postgresql://')

      raise 'PostgreSQL migrations require facet migrate from the source app'
    end

    def services(build, args)
      connection = database(build, args)
      Services.new(database: connection, jobs: job_queue(connection), cache: cache_store(connection),
                   mailer: @mailer&.call)
    end

    def cache_store(connection)
      return @cache unless @cache == :sql
      raise 'SQL cache requires a database connection' unless connection

      dialect = if defined?(SQLite3::Database) && connection.is_a?(SQLite3::Database)
                  :sqlite
                elsif defined?(Facet::Postgres) && connection.is_a?(Facet::Postgres)
                  :postgresql
                else
                  raise 'SQL cache has an unsupported database connection'
                end
      Facet::Cache::SQLStore.new(connection, dialect: dialect)
    end

    def job_queue(connection)
      return unless @jobs
      raise 'Jobs require require "facet/jobs" in the application' unless defined?(Facet::Jobs::Queue)

      Facet::Jobs::Queue.new(connection, @jobs) if defined?(Facet::Jobs::Queue)
    end
  end
end
