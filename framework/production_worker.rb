module HTTP
  class ProductionJob
    attr_reader :deadline

    def initialize(connection, head, body, deadline)
      @connection = connection
      @head = head
      @body = body
      @deadline = deadline
      @response = nil
      @report = connection.report
    end

    def run(build, operations)
      response = HTTP.dispatch(@head, @body, build, operations, "", Routes, @report)
      raise TypeError, "Invalid response status" unless response.code.is_a?(Integer) && (100..999).cover?(response.code)
      raise TypeError, "Invalid response body" unless response.body.is_a?(String)
      raise TypeError, "Invalid response headers" unless response.type.is_a?(String) && response.location.is_a?(String) && response.set_cookie.is_a?(String) && response.session_cookie.is_a?(String) && response.cache_control.is_a?(String)

      @response = response
      @report&.response_ready
    rescue StandardError, ScriptError => error
      @response = Response.text("Internal server error", 500)
      # Keep the reporter on the handler slot so it can wait without stalling the socket loop.
      @report&.complete(@response.code, error)
    end

    def deliver(stopping)
      return if @connection.socket.closed?

      @connection.finish(@response, stopping)
      @connection.write
    end

    def reject
      return if @connection.socket.closed?

      @report.route = "rejected" if @report
      @connection.finish(Response.text("Service unavailable", 503), true)
    end
  end

  # Only the server thread touches connections. Slots run handlers and notify
  # the server through a pipe when their results are ready.
  class ProductionPool
    attr_reader :reader, :connection_limit

    def initialize(build, operations_slots)
      @stopping = false
      @pending = Queue.new
      @completed = Queue.new
      @reader, @writer = IO.pipe
      @queue = []
      @active = 0
      @capacity = operations_slots.size
      @queue_limit = ENV.fetch("FACET_LOCAL_QUEUE_LIMIT").to_i
      @connection_limit = 128 + @capacity + @queue_limit
      @queue_timeout = ENV.fetch("FACET_QUEUE_TIMEOUT", "2").to_i
      @threads = operations_slots.map do |operations|
        Thread.new(operations) do |slot_operations|
          loop do
            job = @pending.pop
            break if job.nil?

            if job.is_a?(ProductionJob)
              job.run(build, slot_operations)
              @completed << job
              @writer.write_nonblock(".", exception: false)
            end
          end
        end
      end
    end

    def stopping?
      @stopping
    end

    def stop
      @stopping = true
    end

    def schedule(connection, head, body)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      advance(now)
      job = ProductionJob.new(connection, head, body, now + @queue_timeout)
      if stopping?
        job.reject
      elsif @queue.empty? && @active < @capacity
        submit(job)
      elsif @queue.size >= @queue_limit
        job.reject
      else
        @queue << job
      end
    end

    def update(now)
      if @threads.any? { |thread| !thread.alive? }
        raise "Facet worker slot exited unexpectedly"
      end

      advance(now)
    end

    def complete
      @reader.read_nonblock(8192, exception: false)
      until @completed.empty?
        job = @completed.pop
        if job.is_a?(ProductionJob)
          @active -= 1
          advance(Process.clock_gettime(Process::CLOCK_MONOTONIC))
          job.deliver(stopping?)
        end
      end
    end

    def close
      @pending.close
      @threads.each { |thread| thread.join }
      @writer.close
      @reader.close
    end

    private

    def advance(now)
      while (job = @queue.first)
        if stopping? || job.deadline <= now
          @queue.shift
          job.reject
        elsif @active < @capacity
          @queue.shift
          submit(job)
        else
          break
        end
      end
    end

    def submit(job)
      @active += 1
      @pending << job
    end
  end

  class ProductionWorker
    def self.run(build, operations_slots)
      control = UNIXSocket.for_fd(SocketHandoff::FD)
      control.close_on_exec = true
      pool = ProductionPool.new(build, operations_slots)
      Signal.trap("TERM") { pool.stop }
      Signal.trap("INT") { pool.stop }
      $stdout.sync = true
      control.write(SocketHandoff::READY)
      HTTP.serve(control, build, ENV.fetch("FACET_ORIGIN"), operations_slots.first, "", pool)
      pool.close
    ensure
      control.close if control && !control.closed?
    end
  end
end
