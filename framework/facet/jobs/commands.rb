require_relative 'worker'

module Facet
  module Jobs
    def self.run_command(argv, database_for, handlers_for, operations_for, reporting_for = nil)
      if argv.first == 'worker'
        run_worker(argv.drop(1), database_for, handlers_for, operations_for, reporting_for)
      elsif argv[1] == 'list'
        failed_only = argv[2] == '--failed'
        args = argv.drop(failed_only ? 3 : 2)
        list(database_for.call(args), failed_only)
      elsif argv[1] == 'prune'
        prune(database_for.call(argv.drop(2)))
      else
        abort 'Usage: server jobs list [--failed] or server jobs prune'
      end
    end

    def self.seconds(key, default_value)
      value = Float(ENV.fetch(key, default_value))
      raise ArgumentError if !value.finite? || value <= 0 || value > 9_000_000_000_000_000

      value
    rescue ArgumentError
      abort "#{key} must be a positive number of seconds"
    end

    def self.run_worker(args, database_for, handlers_for, operations_for, reporting_for)
      phase = 'startup'
      Reporting.configure(reporting_for.call) if reporting_for
      reporting = Reporting.config
      database = database_for.call(args)
      abort 'SQL jobs require a database connection' unless database
      handlers = handlers_for.call
      operations = operations_for.call(args)
      poll = seconds('FACET_JOBS_POLL_SECONDS', '1')
      lease = seconds('FACET_JOBS_LEASE_SECONDS', '60')
      renewal = seconds('FACET_JOBS_RENEW_SECONDS', '15')
      abort 'FACET_JOBS_RENEW_SECONDS must be less than FACET_JOBS_LEASE_SECONDS' if renewal >= lease

      worker = Worker.new(Store.new(database), handlers, operations, poll_seconds: poll, lease_seconds: lease,
                                                                     renew_seconds: renewal)
      Signal.trap('TERM') { worker.stop }
      Signal.trap('INT') { worker.stop }
      phase = 'run'
      worker.run
    rescue StandardError, ScriptError => e
      fields = { 'phase' => phase, 'exception_class' => Reporting.exception_class(e) }
      reporting ||= Reporting::Config.new
      reporting.emit(:error, 'worker_error', fields)
      reporting.report(e, fields.merge('event' => 'worker_error'))
      exit 1
    end

    def self.list(database, failed_only)
      summaries = Store.new(database).list(failed_only: failed_only, limit: 50)
      puts JSON.generate(summaries)
    end

    def self.prune(database)
      success_retention = (seconds('FACET_JOBS_SUCCESS_RETENTION_SECONDS', '86400') * 1_000).ceil
      failure_retention = (seconds('FACET_JOBS_FAILURE_RETENTION_SECONDS', '604800') * 1_000).ceil
      store = Store.new(database)
      now = Jobs.now
      pruned = 0
      loop do
        count = store.prune(now: now, succeeded_ms: success_retention, failed_ms: failure_retention, batch_size: 500)
        pruned += count
        break if count < 500
      end
      puts JSON.generate({ 'pruned' => pruned })
    end
  end
end
