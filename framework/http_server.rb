module HTTP
  MAX_CONNECTIONS = 128

  class Connection
    TIMEOUT = 5.0
    MAX_REQUESTS = 1000

    attr_reader :socket, :deadline

    def initialize(socket, origin, now)
      @socket = socket
      @input = RequestBuffer.new(origin)
      @output = "".b
      @sent = 0
      @requests = 0
      @closing = false
      @pending = false
      @deadline = now + TIMEOUT
    end

    def writing?
      !@output.empty?
    end

    def pending?
      @pending
    end

    def buffered?
      !@input.empty?
    end

    def read(build, origin, operations, dev_version, production, pool)
      bytes = @socket.read_nonblock(8192, exception: false)
      if bytes.nil?
        if @input.empty?
          @socket.close
        else
          queue(Response.text("Bad request", 400), false, "")
          write(build, origin, operations, dev_version, production, pool)
        end
      elsif bytes.is_a?(String)
        @input.append(bytes)
        prepare(build, origin, operations, dev_version, production, pool)
        write(build, origin, operations, dev_version, production, pool) if writing?
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def write(build, origin, operations, dev_version, production, pool)
      chunk = @sent.zero? && @output.bytesize <= 65_536 ? @output : @output.byteslice(@sent, 65_536)
      written = @socket.write_nonblock(chunk, exception: false)
      return unless written.is_a?(Integer)

      @sent += written
      return if @sent < @output.bytesize

      if @closing
        @socket.close
      else
        @output = "".b
        @sent = 0
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
        prepare(build, origin, operations, dev_version, production, pool)
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def prepare(build, origin, operations, dev_version, production, pool)
      return if pool && !pool.available?

      head = @input.next_head
      return unless head && @input.ready?(head)

      @requests += 1
      if pool && !head.error
        body = @input.take_body(head)
        @pending = true
        pool.submit(self, head, body)
      else
        body = head.error ? "".b : @input.take_body(head)
        response = HTTP.route_response(head, body, build, origin, operations, dev_version, production)
        complete(head, response, production)
      end
    rescue StandardError => error
      fail_request(HTTP.route_error(error, production))
    end

    def complete(head, response, production)
      @pending = false
      queue(response, head.keep_alive? && @requests < MAX_REQUESTS && response.code >= 200, head.method)
    rescue StandardError => error
      fail_request(HTTP.route_error(error, production))
    end

    def fail_request(response)
      @pending = false
      queue(response, false, "")
    end

    private

    def queue(response, keep_alive, method)
      @closing = !keep_alive
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      @output = HTTP.response_head(response, keep_alive).b
      @output << response.body.b if method != "HEAD" && HTTP.response_has_body?(response)
    end
  end

  # Only this loop owns client sockets. A handler can finish out of order
  # across connections, and each connection can have one response in flight.
  def self.serve(listener, build, origin, handler_operations, dev_version, production)
    connections = {}
    operations = handler_operations.fetch(0)
    pool = nil
    if handler_operations.length > 1
      pool = HandlerPool.new(build, origin, dev_version, production, handler_operations)
    end
    listener_fd = listener.fileno
    completion_fd = pool ? pool.reader.fileno : -1
    readers = []
    writers = []
    loop do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      readers.clear
      writers.clear
      connections.delete_if do |_fd, connection|
        socket = connection.socket
        pending = pool && connection.pending?
        if socket.closed? || (!pending && connection.deadline <= now)
          socket.close unless socket.closed?
          true
        else
          unless pending
            if pool && !connection.writing? && connection.buffered?
              connection.prepare(build, origin, operations, dev_version, production, pool)
              pending = connection.pending?
            end
            if connection.writing?
              writers << socket
            elsif !pending && (!pool || pool.available?)
              readers << socket
            end
          end
          false
        end
      end
      readers << listener if connections.size < MAX_CONNECTIONS
      readers << pool.reader if pool

      ready = IO.select(readers, writers, nil, 0.25)
      next if ready.nil?

      ready[1].each do |socket|
        connections.fetch(socket.fileno).write(build, origin, operations, dev_version, production, pool)
      end
      ready[0].each do |socket|
        fd = socket.fileno
        if fd == listener_fd
          accept_connection(listener, connections, build, origin, operations, dev_version, production, now, pool)
        elsif pool && fd == completion_fd
          pool.complete(production)
        elsif !pool || pool.available?
          connection = connections.fetch(fd)
          connection.read(build, origin, operations, dev_version, production, pool)
          if pool
            # Give other ready sockets first pick of the next free slot.
            connections.delete(fd)
            connections[fd] = connection
          end
        end
      end
    end
  ensure
    pool.close if pool
    connections.each_value { |connection| connection.socket.close unless connection.socket.closed? }
  end

  def self.accept_connection(listener, connections, build, origin, operations, dev_version, production, now, pool)
    client = listener.accept_nonblock(exception: false)
    return if client == :wait_readable

    connection = Connection.new(client, origin, now)
    connections[client.fileno] = connection
    connection.read(build, origin, operations, dev_version, production, pool) if !pool || pool.available?
  rescue Errno::ECONNABORTED, Errno::ECONNRESET
    # A peer can disconnect before the listener accepts it.
  end
end
