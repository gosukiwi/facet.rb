require "facet/jobs"
require "json"
require "socket"
require_relative "database"

Application = Facet::Application.new(
  database: ->(build, args) {
    raise "private-startup" if ENV["FACET_TEST_WORKER_FAILURE"] == "1"
    JobsTestDatabase.open(build, args)
  },
  jobs: {"deliver" => ->(operations, args) { operations.deliver(args) }},
  operations: ->(services) { DeliveryOperations.new(services.database, services.jobs, services.role) },
  reporting: -> {
    raise "private-reporting-startup" if ENV["FACET_TEST_WORKER_FAILURE"] == "reporting"
    if ENV["FACET_TEST_WORKER_FAILURE"] == "invalid-reporting"
      {}
    else
      Facet::Reporting::Config.new(level: ENV.fetch("FACET_TEST_REPORTING_LEVEL", "info"), reporter: ->(error, context) {
        klass = nil
        original = false
        if error
          klass = error.class.name
          original = ["Fixture failure for private-attempt", "private-startup"].include?(error.message)
        end
        puts JSON.generate({"context" => context, "exception_class" => klass, "original_error" => original})
        raise NotImplementedError, "private-reporter" if ENV["FACET_TEST_REPORTER_FAILURE"] == "1"
      })
    end
  }
)

class DeliveryOperations
  def initialize(database, jobs, role)
    @database = database
    @jobs = jobs
    @role = role
  end

  def enqueue(form)
    raise "enqueue requires web role" unless @role == :web
    key = form.fetch("key")
    @database.execute("BEGIN", [])
    begin
      @database.execute("INSERT INTO requests (name) VALUES ($1)", [key])
      args = {"key" => key, "data" => [true, {"count" => 42}], "port" => form["port"].to_i}
      id = @jobs.enqueue("deliver", args, available_at: Time.now + form["delay"].to_i)
      if form["rollback"] == "yes"
        @database.execute("ROLLBACK", [])
        return 0
      end
      @database.execute("COMMIT", [])
      id
    rescue StandardError
      @database.execute("ROLLBACK", [])
      raise
    end
  end

  def deliver(args)
    raise "delivery requires worker role" unless @role == :worker
    port = args.fetch("port")
    if port > 0
      socket = TCPSocket.new("127.0.0.1", port)
      begin
        socket.write(Process.pid.to_s + "\n")
        raise NotImplementedError, "Fixture failure for #{args.fetch("key")}" unless socket.read(1) == "y"
      ensure
        socket.close
      end
    end
    @database.execute("INSERT INTO deliveries (name, data) VALUES ($1, $2)",
                      [args.fetch("key"), JSON.generate(args.fetch("data"))])
  end
end
