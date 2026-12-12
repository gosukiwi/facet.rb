# frozen_string_literal: true

require_relative 'facet/environment'

module HTTP
  # Tracks a single request while the worker queues and runs it.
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
      response = Dispatcher.new(build, operations).dispatch(@head, @body, @report)
      validate_response(response)
      @response = response
      @report&.response_ready
    rescue StandardError, ScriptError => e
      @response = HTTP.error_response(@head)
      # Keep the reporter on the handler slot so it can wait without stalling the socket loop.
      @report&.complete(@response.code, e)
    end

    def deliver(stopping)
      return if @connection.socket.closed?

      @connection.finish(@response, close: stopping)
      @connection.write
    end

    def reject
      return if @connection.socket.closed?

      @report.route = 'rejected' if @report
      @connection.finish(Response.text('Service unavailable', 503), close: true)
    end

    private

    def validate_response(response)
      raise TypeError, 'Invalid response status' unless response.code.is_a?(Integer) && (100..999).cover?(response.code)
      raise TypeError, 'Invalid response body' unless response.body.is_a?(String)

      headers = [response.type, response.location, response.set_cookie, response.session_cookie, response.cache_control]
      raise TypeError, 'Invalid response headers' unless headers.all? { |header| header.is_a?(String) }
    end
  end

  # Only the server thread touches connections. Slots run handlers and notify
  # the server through a pipe when their results are ready.
  class ProductionPool
    attr_reader :reader, :connection_limit

    def initialize(build, operations_slots, env: Facet::Environment.new)
      @capacity = operations_slots.size
      @queue_limit = env.fetch('FACET_LOCAL_QUEUE_LIMIT').to_i
      @connection_limit = 128 + @capacity + @queue_limit
      @queue_timeout = env.fetch('FACET_QUEUE_TIMEOUT', '2').to_i
      initialize_queues
      @threads = operations_slots.map { |operations| start_slot(build, operations) }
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
      if stopping? || queue_full?
        job.reject
      elsif @queue.empty? && @active < @capacity
        submit(job)
      else
        @queue << job
      end
    end

    def update(now)
      raise 'Facet worker slot exited unexpectedly' if @threads.any? { |thread| !thread.alive? }

      advance(now)
    end

    def complete
      @reader.read_nonblock(8192, exception: false)
      until @completed.empty?
        job = @completed.pop
        next unless job.is_a?(ProductionJob)

        @active -= 1
        advance(Process.clock_gettime(Process::CLOCK_MONOTONIC))
        job.deliver(stopping?)
      end
    end

    def close
      @pending.close
      @threads.each(&:join)
      @writer.close
      @reader.close
    end

    private

    def initialize_queues
      @stopping = false
      @pending = Queue.new
      @completed = Queue.new
      @reader, @writer = IO.pipe
      @queue = []
      @active = 0
    end

    def start_slot(build, operations)
      Thread.new(operations) do |slot_operations|
        loop do
          job = @pending.pop
          break if job.nil?

          next unless job.is_a?(ProductionJob)

          job.run(build, slot_operations)
          notify_complete(job)
        end
      end
    end

    def notify_complete(job)
      @completed << job
      @writer.write_nonblock('.', exception: false)
    end

    def queue_full?
      return false if @queue.empty? && @active < @capacity

      @queue.size >= @queue_limit
    end

    def advance(now)
      while (job = @queue.first)
        expired = stopping? || job.deadline <= now
        break unless expired || @active < @capacity

        @queue.shift
        expired ? job.reject : submit(job)
      end
    end

    def submit(job)
      @active += 1
      @pending << job
    end
  end

  # Receives connections and runs HTTP handlers in a worker process.
  class ProductionWorker
    def self.run(build, operations_slots, env: Facet::Environment.new)
      control = UNIXSocket.for_fd(SocketHandoff::FD)
      control.close_on_exec = true
      pool = ProductionPool.new(build, operations_slots, env: env)
      configure_control(control, pool)
      Server.new(control, env.fetch('FACET_ORIGIN'), nil, pool).run
      pool.close
    ensure
      control.close if control && !control.closed?
    end

    def self.configure_control(control, pool)
      Signal.trap('TERM') { pool.stop }
      Signal.trap('INT') { pool.stop }
      $stdout.sync = true
      control.write(SocketHandoff::READY)
    end

    private_class_method :configure_control
  end
end
