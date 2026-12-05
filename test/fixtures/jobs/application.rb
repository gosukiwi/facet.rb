require "facet/jobs"
require "json"
require "socket"
require_relative "database"

module Application
  def self.database(build, args)
    JobsTestDatabase.open(build, args)
  end

  def self.operations(build, args)
    DeliveryOperations.new(database(build, args))
  end

  def self.jobs
    {"deliver" => ->(operations, args) { operations.deliver(args) }}
  end
end

class DeliveryOperations
  def initialize(database)
    @database = database
    @jobs = Facet::Jobs::Queue.new(database, Application.jobs)
  end

  def enqueue(form)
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
    port = args.fetch("port")
    if port > 0
      socket = TCPSocket.new("127.0.0.1", port)
      begin
        socket.write(Process.pid.to_s + "\n")
        raise "Fixture failure for #{args.fetch("key")}" unless socket.read(1) == "y"
      ensure
        socket.close
      end
    end
    @database.execute("INSERT INTO deliveries (name, data) VALUES ($1, $2)",
                      [args.fetch("key"), JSON.generate(args.fetch("data"))])
  end
end
