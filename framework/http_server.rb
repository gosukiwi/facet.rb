module HTTP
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
      @deadline = now + TIMEOUT
    end

    def writing?
      !@output.empty?
    end

    def read(build, origin, operations, dev_version, production)
      bytes = @socket.read_nonblock(8192, exception: false)
      if bytes.nil?
        if @input.empty?
          @socket.close
        else
          queue(Response.text("Bad request", 400), false, "")
          write(build, origin, operations, dev_version, production)
        end
      elsif bytes.is_a?(String)
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT if @input.empty? && !bytes.empty?
        @input.append(bytes)
        prepare(build, origin, operations, dev_version, production)
        write(build, origin, operations, dev_version, production) if writing?
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def write(build, origin, operations, dev_version, production)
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
        prepare(build, origin, operations, dev_version, production)
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    private

    def prepare(build, origin, operations, dev_version, production)
      head = @input.next_head
      return unless head && @input.ready?(head)

      @requests += 1
      response = head.error || HTTP.dispatch(head, @input.take_body(head), build, operations, dev_version)
      if origin.start_with?("https://") && !response.set_cookie.empty?
        response = response.with_cookie(response.set_cookie + "; Secure")
      end
      puts "request status=#{response.code}" if production
      queue(response, head.keep_alive? && @requests < MAX_REQUESTS && response.code >= 200, head.method)
    rescue StandardError => error
      warn(production ? "request status=500" : error.message)
      queue(Response.text("Internal server error", 500), false, "")
    end

    def queue(response, keep_alive, method)
      @closing = !keep_alive
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      @output = HTTP.response_head(response, keep_alive).b
      @output << response.body.b if method != "HEAD" && HTTP.response_has_body?(response)
    end
  end

  # Socket waits are concurrent. Route handlers still run in order on one
  # worker, so existing apps can keep sharing their operations object.
  def self.serve(listener, build, origin, operations, dev_version, production)
    connections = {}
    listener_fd = listener.fileno
    readers = []
    writers = []
    loop do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      readers.clear
      writers.clear
      connections.delete_if do |_fd, connection|
        socket = connection.socket
        if close_expired(connection, now)
          true
        else
          if connection.writing?
            writers << socket
          else
            readers << socket
          end
          false
        end
      end
      readers << listener if connections.size < 128

      ready = IO.select(readers, writers, nil, 0.25)
      next if ready.nil?

      ready[1].each do |socket|
        fd = socket.fileno
        connection = connections.fetch(fd)
        if close_expired(connection, Process.clock_gettime(Process::CLOCK_MONOTONIC))
          connections.delete(fd)
        else
          connection.write(build, origin, operations, dev_version, production)
        end
      end
      ready[0].each do |socket|
        fd = socket.fileno
        if fd == listener_fd
          accept_connection(listener, connections, build, origin, operations, dev_version, production)
        else
          connection = connections.fetch(fd)
          if close_expired(connection, Process.clock_gettime(Process::CLOCK_MONOTONIC))
            connections.delete(fd)
          else
            connection.read(build, origin, operations, dev_version, production)
          end
        end
      end
    end
  end
  def self.close_expired(connection, now)
    socket = connection.socket
    return true if socket.closed?
    return false if connection.deadline > now

    socket.close
    true
  end

  def self.accept_connection(listener, connections, build, origin, operations, dev_version, production)
    client = listener.accept_nonblock(exception: false)
    return if client == :wait_readable

    connection = Connection.new(client, origin, Process.clock_gettime(Process::CLOCK_MONOTONIC))
    connections[client.fileno] = connection
    connection.read(build, origin, operations, dev_version, production)
  rescue Errno::ECONNABORTED, Errno::ECONNRESET
    # A peer can disconnect before the listener accepts it.
  end
end
