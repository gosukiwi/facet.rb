module HTTP
  class HandlerJob
    def initialize(connection, head, body)
      @connection = connection
      @head = head
      @body = body
      @response = nil
      @failed = false
    end

    def run(build, origin, operations, dev_version, production)
      @response = HTTP.route_response(@head, @body, build, origin, operations, dev_version, production)
    rescue StandardError => error
      @response = HTTP.route_error(error, production)
      @failed = true
    end

    def deliver(production)
      if @failed
        @connection.fail_request(@response)
      else
        @connection.complete(@head, @response, production)
      end
    end
  end

  class HandlerPool
    attr_reader :reader

    def initialize(build, origin, dev_version, production, handler_operations)
      @pending = Queue.new
      @completed = Queue.new
      @reader, @writer = IO.pipe
      @capacity = handler_operations.size
      @in_flight = 0
      # Queue values are untyped in Spinel. Narrow the received job before
      # calling its methods so the compiler can bind them directly.
      @threads = handler_operations.map do |operations|
        Thread.new(operations) do |slot_operations|
          loop do
            job = @pending.pop
            break if job.nil?

            if job.is_a?(HandlerJob)
              job.run(build, origin, slot_operations, dev_version, production)
              @completed << job
              @writer.write_nonblock(".", exception: false)
            end
          end
        end
      end
    end

    def available?
      @in_flight < @capacity
    end

    def submit(connection, head, body)
      @pending << HandlerJob.new(connection, head, body)
      @in_flight += 1
    end

    # Completions live in the queue. A byte only wakes the socket loop,
    # so a full pipe already represents a pending wake-up.
    def complete(production)
      @reader.read_nonblock(8192, exception: false)
      until @completed.empty?
        job = @completed.pop
        if job.is_a?(HandlerJob)
          @in_flight -= 1
          job.deliver(production)
        end
      end
    end

    def close
      @pending.close
      @threads.each { |thread| thread.join }
      @writer.close
      @reader.close
    end
  end
end
