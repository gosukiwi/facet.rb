# frozen_string_literal: true

require_relative '../environment'
require_relative 'worker'

module Facet
  # Runs and manages application jobs stored in the configured database.
  module Jobs
    def self.run_command(argv, database_for, handlers_for, operations_for, reporting_for = nil, retention: nil, # rubocop:disable Metrics/ParameterLists
                         env: Environment.new)
      if argv.first == 'worker'
        return run_worker(argv.drop(1), database_for, handlers_for, operations_for, reporting_for, env: env)
      end

      case argv[1]
      when 'list' then list_command(argv, database_for)
      when 'prune' then prune(database_for.call(argv.drop(2)), retention)
      else abort 'Usage: server jobs list [--failed] or server jobs prune'
      end
    end

    def self.list_command(argv, database_for)
      failed_only = argv[2] == '--failed'
      args = argv.drop(failed_only ? 3 : 2)
      list(database_for.call(args), failed_only)
    end
    private_class_method :list_command

    def self.seconds(key, default_value, env: Environment.new)
      value = Float(env.fetch(key, default_value))
      raise ArgumentError if !value.finite? || value <= 0 || value > 9_000_000_000_000_000

      value
    rescue ArgumentError
      abort "#{key} must be a positive number of seconds"
    end

    def self.run_worker(args, database_for, handlers_for, operations_for, reporting_for, env: Environment.new) # rubocop:disable Metrics/ParameterLists
      phase = 'startup'
      Reporting.configure(reporting_for.call) if reporting_for
      reporting = Reporting.config
      worker = build_worker(args, database_for, handlers_for, operations_for, env: env)
      trap_signals(worker)
      phase = 'run'
      worker.run
    rescue StandardError, ScriptError => e
      report_worker_error(phase, reporting, e)
      exit 1
    end

    def self.build_worker(args, database_for, handlers_for, operations_for, env: Environment.new)
      database = database_for.call(args)
      abort 'SQL jobs require a database connection' unless database

      handlers = handlers_for.call
      operations = operations_for.call(args)
      Worker.new(Store.new(database), handlers, operations, worker_timing(env: env))
    end
    private_class_method :build_worker

    def self.worker_timing(env: Environment.new)
      poll = seconds('FACET_JOBS_POLL_SECONDS', '1', env: env)
      lease = seconds('FACET_JOBS_LEASE_SECONDS', '60', env: env)
      renewal = seconds('FACET_JOBS_RENEW_SECONDS', '15', env: env)
      abort 'FACET_JOBS_RENEW_SECONDS must be less than FACET_JOBS_LEASE_SECONDS' if renewal >= lease

      { poll_seconds: poll, lease_seconds: lease, renew_seconds: renewal }
    end
    private_class_method :worker_timing

    def self.trap_signals(worker)
      Signal.trap('TERM') { worker.stop }
      Signal.trap('INT') { worker.stop }
    end
    private_class_method :trap_signals

    def self.report_worker_error(phase, reporting, error)
      fields = { 'phase' => phase, 'exception_class' => Reporting.exception_class(error) }
      reporting ||= Reporting::Config.new
      reporting.emit(:error, 'worker_error', fields)
      reporting.report(error, fields.merge('event' => 'worker_error'))
    end
    private_class_method :report_worker_error

    def self.list(database, failed_only)
      summaries = Store.new(database).list(failed_only: failed_only, limit: 50)
      puts JSON.generate(summaries)
    end

    def self.prune(database, retention)
      retention ||= {}
      success_retention = retention_ms(retention.fetch(:succeeded, 86_400))
      failure_retention = retention_ms(retention.fetch(:failed, 604_800))
      pruned = prune_batches(Store.new(database), Jobs.now, success_retention, failure_retention)
      puts JSON.generate({ 'pruned' => pruned })
    end

    def self.retention_ms(seconds)
      unless seconds.is_a?(Integer) && seconds.positive? && seconds <= 9_000_000_000_000_000
        raise ArgumentError, 'job retention must be a positive integer in seconds'
      end

      seconds * 1_000
    end
    private_class_method :retention_ms

    def self.prune_batches(store, now, success_retention, failure_retention)
      pruned = 0
      loop do
        count = store.prune(now: now, succeeded_ms: success_retention, failed_ms: failure_retention, batch_size: 500)
        pruned += count
        break if count < 500
      end
      pruned
    end
    private_class_method :prune_batches
  end
end
