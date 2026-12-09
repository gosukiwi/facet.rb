# frozen_string_literal: true

# Emits the native Ruby entry point around the compiled route dispatch.
class BuildServerEntry
  RUNTIME = <<~'RUBY'
    require "facet"
    require "facet/environment"
    Facet::Environment.load_file
    command = case ARGV.first
              when "migrate" then :migrate
              when "worker", "jobs" then :jobs
              else :http
              end
    Facet::BasePath.configure if command == :http

    module Facet
      EXECUTABLE = %<executable>s
      BUILD_DIR = %<runtime>s
    end

  RUBY

  STARTUP = <<~'RUBY'

    if ENV["FACET_ENV"] == "production"
      %<release_required>s
      if ENV["FACET_WORKER"] == "1"
        Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
        operations_slots = Array.new(ENV.fetch("FACET_HANDLERS_PER_WORKER").to_i) do
          Application.handler_slot(%<operations_build>s, ARGV.drop(1))
        end
        HTTP::ProductionWorker.run(Facet::BUILD_DIR, operations_slots)
      else
        HTTP::Production.new(Facet::EXECUTABLE, ARGV).run
      end
    else
      Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
      port = ARGV.fetch(0, "3000").to_i
      slot = Application.handler_slot(%<operations_build>s, ARGV.drop(1))
      HTTP.run(Facet::BUILD_DIR, port, slot%<dev_argument>s)
    end
  RUBY

  JOBS = <<~'RUBY'
    if command == :jobs
      if defined?(Facet::Jobs) && Application.jobs_configured?
        database = ->(args) { Application.database(%<operations_build>s, args) }
        handlers = -> { Application.jobs }
        operations = ->(args) { Application.operations(%<operations_build>s, args) }
        Facet::Jobs.run_command(ARGV, database, handlers, operations, reporting, retention: Application.job_retention)
        exit
      end
      abort 'Job commands require an application jobs registry and require "facet/jobs" in the application.'
    end

  RUBY
  MIGRATIONS = <<~'RUBY'
    require "facet/sqlite_migrations"

    if command == :migrate
      Facet::SQLiteMigrations.run(Application.migration_database(%<operations_build>s, ARGV.drop(1)), [
    %<entries>s
      ])
      exit
    end

  RUBY

  def initialize(root, runtime, dev_version)
    @root = root
    @runtime = runtime
    @dev_version = dev_version
    @operations_build = dev_version ? File.join(root, 'build').dump : 'Facet::BUILD_DIR'
  end

  def source(imports, dispatch)
    [runtime_source, imports.map { |path| "require_relative #{path.dump}\n" }.join,
     migration_entry, "\nreporting = -> { Application.reporting }\n\n",
     format(JOBS, operations_build: @operations_build), dispatch, startup].join
  end

  private

  def runtime_source
    executable = @dev_version ? '""' : 'HTTP::Production.executable_path($PROGRAM_NAME)'
    runtime = @dev_version ? @runtime.dump : 'File.dirname(EXECUTABLE)'
    format(RUNTIME, executable: executable, runtime: runtime)
  end

  def startup
    required = 'raise "Production requires a release build"' if @dev_version
    version = ", #{@dev_version.dump}" if @dev_version
    format(STARTUP, operations_build: @operations_build, release_required: required, dev_argument: version)
  end

  def migration_entry
    migrations = Facet::Migrate.files(@root)
    return "\nexit if command == :migrate\n\n" if migrations.empty?

    entries = migrations.map do |version, path|
      fields = [version.to_s, File.basename(path), File.read(path)]
      "      [#{fields.map(&:dump).join(', ')}],"
    end
    format(MIGRATIONS, operations_build: @operations_build, entries: entries.join("\n"))
  end
end
