# frozen_string_literal: true

# Emits the native Ruby entry point around the compiled route dispatch.
class BuildServerEntry
  RUNTIME = <<~'RUBY'
    require "facet"
    require "facet/environment"
    Facet::Environment.load_file
    env = Facet::Environment.new
    command = case ARGV.first
              when "migrate" then :migrate
              when "worker", "jobs" then :jobs
              else :http
              end
    Facet::BasePath.configure(env.fetch("FACET_BASE_PATH", "/")) if command == :http

    module Facet
      EXECUTABLE = %<executable>s
      BUILD_DIR = %<runtime>s
      BROWSER_RUNTIME_ENABLED = %<browser_runtime_enabled>s
    end

  RUBY

  STARTUP = <<~'RUBY'

    if env["FACET_ENV"] == "production"
      %<release_required>s
      if env["FACET_WORKER"] == "1"
        Facet::Reporting.configure(reporting.call) if defined?(Facet::Reporting)
        operations_slots = Array.new(env.fetch("FACET_HANDLERS_PER_WORKER").to_i) do
          Application.handler_slot(%<operations_build>s, ARGV.drop(1))
        end
        HTTP::ProductionWorker.run(Facet::BUILD_DIR, operations_slots, env: env)
      else
        HTTP::Production.new(Facet::EXECUTABLE, ARGV, env: env).run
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
        Facet::Jobs.run_command(ARGV, database, handlers, operations, reporting, retention: Application.job_retention, env: env)
        exit
      end
      abort 'Job commands require an application jobs registry and require "facet/jobs" in the application.'
    end

  RUBY
  MIGRATIONS = <<~'RUBY'
    require "facet/migrations"

    if command == :migrate
      args = ARGV.drop(1)
      Facet::Migrations.run_command(-> { Application.migration_database(%<operations_build>s, args) }, args, [
    %<entries>s
      ])
      exit
    end

  RUBY
  EMPTY_MIGRATIONS = <<~'RUBY'
    require "facet/migration_runner"

    if command == :migrate
      Facet::MigrationRunner.parse_command(ARGV.drop(1))
      exit
    end

  RUBY

  def initialize(root, runtime, dev_version)
    @root = root
    @runtime = runtime
    @dev_version = dev_version
    @operations_build = dev_version ? File.join(root, 'build').dump : 'Facet::BUILD_DIR'
  end

  def source(imports, dispatch, browser_runtime_enabled)
    [runtime_source(browser_runtime_enabled), imports.map { |path| "require_relative #{path.dump}\n" }.join,
     migration_entry, "\nreporting = -> { Application.reporting }\n\n",
     format(JOBS, operations_build: @operations_build), dispatch, startup].join
  end

  private

  def runtime_source(browser_runtime_enabled)
    executable = @dev_version ? '""' : 'HTTP::Production.executable_path($PROGRAM_NAME)'
    runtime = @dev_version ? @runtime.dump : 'File.dirname(EXECUTABLE)'
    format(RUNTIME, executable: executable, runtime: runtime, browser_runtime_enabled: browser_runtime_enabled)
  end

  def startup
    required = 'raise "Production requires a release build"' if @dev_version
    version = ", #{@dev_version.dump}" if @dev_version
    format(STARTUP, operations_build: @operations_build, release_required: required, dev_argument: version)
  end

  def migration_entry
    migrations = Facet::Migrate.files(@root)
    return EMPTY_MIGRATIONS if migrations.empty?

    entries = migrations.map { |entry| format_migration_entry(entry) }
    format(MIGRATIONS, operations_build: @operations_build, entries: entries.join("\n"))
  end

  def format_migration_entry(entry)
    fields = [entry[:version].to_s, entry[:name], File.read(entry[:up_path]),
              entry[:down_path] ? File.read(entry[:down_path]) : nil]
    "      [#{fields.map { |value| value.nil? ? 'nil' : value.dump }.join(', ')}],"
  end
end
