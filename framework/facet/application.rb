# frozen_string_literal: true

require_relative 'environment'
require_relative 'database'
require_relative 'cache'
require_relative 'cache/sql'
require_relative 'mail/configuration'
require_relative 'session/sql'
require_relative 'rate_limit/sql'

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

    attr_reader :jobs, :job_retention

    # rubocop:disable Metrics/MethodLength, Metrics/ParameterLists
    def initialize(operations:, database: nil, jobs: nil, session: nil, reporting: nil, rate_limit_store: nil,
                   sqlite_synchronous: 'FULL', cache: nil, mail: nil, mailer: nil, job_retention: nil,
                   env: Facet::Environment.new)
      @database = database
      @sqlite_synchronous = sqlite_synchronous
      @jobs = jobs
      @job_retention = job_retention
      @session = session
      @rate_limit_store = rate_limit_store
      @reporting = reporting
      @operations = operations
      @cache = cache == :memory ? Facet::Cache::MemoryStore.new : cache
      @mail = mail
      @mailer = mailer
      @env = env
    end
    # rubocop:enable Metrics/MethodLength, Metrics/ParameterLists

    def database(build, args)
      return @database.call(build, args) if @database

      Facet::Database.from_env(environment: @env, sqlite_synchronous: @sqlite_synchronous)
    end

    def migration_database(build, args)
      selected = @env['FACET_DATABASE']
      reject_native_postgres(selected || args.first)
      if @database
        return @database.call(build, selected.nil? || args.empty? ? args : [selected] + args.drop(1))
      end

      Facet::Database.from_env(environment: @env, sqlite_synchronous: @sqlite_synchronous, fallback_path: args.first)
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
      HandlerSlot.new(operations, session_config(shared), rate_limit_store(shared))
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
                   mailer: configured_mailer)
    end

    def configured_mailer
      return @mailer.call if @mailer
      return unless @mail

      Facet::Mail.configure(mode: @mail.fetch(:mode), from: @mail[:from], preview_dir: @mail[:preview_dir])
    end

    def session_config(services)
      return @session&.call(services) unless @session.is_a?(Integer)
      raise 'SQL sessions require a database connection' unless services.database

      Facet::SessionConfig.new(Facet::Session::SQLStore.new(services.database), @session)
    end

    def rate_limit_store(services)
      return @rate_limit_store&.call(services) unless @rate_limit_store == :sql
      raise 'SQL rate limits require a database connection' unless services.database

      Facet::RateLimit::SQLStore.new(services.database)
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
