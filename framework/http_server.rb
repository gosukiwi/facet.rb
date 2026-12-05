module HTTP
  class Connection
    TIMEOUT = 5.0
    MAX_REQUESTS = 1000

    attr_reader :socket, :deadline

    def initialize(socket, build, origin, operations, dev_version, pool, now)
      @socket = socket
      @build = build
      @origin = origin
      @operations = operations
      @dev_version = dev_version
      @pool = pool
      @input = RequestBuffer.new(origin)
      @output = "".b
      @sent = 0
      @requests = 0
      @closing = false
      @waiting = false
      @method = ""
      @keep_alive = false
      @deadline = now + TIMEOUT
    end

    def writing?
      !@output.empty?
    end

    def waiting?
      @waiting
    end

    def read
      bytes = @socket.read_nonblock(8192, exception: false)
      if bytes.nil?
        if @input.empty?
          @socket.close
        else
          queue(Response.text("Bad request", 400), false, "")
          write
        end
      elsif bytes.is_a?(String)
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT if @input.empty? && !bytes.empty?
        @input.append(bytes)
        prepare
        write if writing?
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def write
      chunk = @sent.zero? && @output.bytesize <= 65_536 ? @output : @output.byteslice(@sent, 65_536)
      written = @socket.write_nonblock(chunk, exception: false)
      return unless written.is_a?(Integer)

      @sent += written
      return if @sent < @output.bytesize

      if @closing || (@pool && @pool.stopping?)
        @socket.close
      else
        @output = "".b
        @sent = 0
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
        prepare
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def finish(response, close = false)
      @waiting = false
      if @origin.start_with?("https://") && !response.set_cookie.empty?
        response = response.with_cookie(response.set_cookie + "; Secure")
      end
      if @origin.start_with?("https://") && !response.session_cookie.empty?
        response = response.with_session_cookie(response.session_cookie + "; Secure")
      end
      puts "request status=#{response.code}" if @pool
      queue(response, !close && @keep_alive && response.code >= 200, @method)
    end

    private

    def prepare
      head = @input.next_head
      return unless head && @input.ready?(head)

      @requests += 1
      @method = head.method
      @keep_alive = head.keep_alive? && @requests < MAX_REQUESTS
      if head.error
        finish(head.error)
        return
      end
      body = @input.take_body(head)
      if @pool
        @waiting = true
        @pool.schedule(self, head, body)
      else
        finish(HTTP.dispatch(head, body, @build, @operations, @dev_version))
      end
    rescue StandardError => error
      # Production handlers contain route errors in their own thread.
      raise if @pool

      warn(error.message)
      queue(Response.text("Internal server error", 500), false, "")
    end

    def queue(response, keep_alive, method)
      @closing = !keep_alive
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      @output = HTTP.response_head(response, keep_alive)
      @output << response.body.b if method != "HEAD" && HTTP.response_has_body?(response)
    end
  end

  def self.serve(listener, build, origin, operations, dev_version, pool = nil)
    connections = {}
    listener_fd = listener.fileno
    connection_limit = pool ? pool.connection_limit : 128
    readers = []
    writers = []
    loop do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      readers.clear
      writers.clear
      if pool
        pool.update(now)
        listener.close if pool.stopping? && !listener.closed?
        readers << pool.reader
      end

      connections.delete_if do |_fd, connection|
        socket = connection.socket
        if close_expired(connection, now)
          true
        elsif connection.waiting?
          false
        elsif connection.writing?
          writers << socket
          false
        elsif pool && pool.stopping?
          socket.close
          true
        else
          readers << socket
          false
        end
      end
      break if pool && pool.stopping? && connections.empty?

      readers << listener if !listener.closed? && connections.size < connection_limit
      ready = IO.select(readers, writers, nil, pool ? 0.05 : 0.25)
      next if ready.nil?

      ready[1].each do |socket|
        fd = socket.fileno
        connection = connections.fetch(fd)
        if close_expired(connection, Process.clock_gettime(Process::CLOCK_MONOTONIC))
          connections.delete(fd)
        else
          connection.write
        end
      end
      ready[0].each do |socket|
        fd = socket.fileno
        if pool && fd == pool.reader.fileno
          pool.complete
        elsif pool && pool.stopping?
          next
        elsif fd == listener_fd
          accept_connection(listener, connections, build, origin, operations, dev_version, pool)
        else
          connection = connections.fetch(fd)
          if close_expired(connection, Process.clock_gettime(Process::CLOCK_MONOTONIC))
            connections.delete(fd)
          else
            connection.read
          end
        end
      end
    end
  ensure
    connections.each_value do |connection|
      connection.socket.close unless connection.socket.closed?
    end
  end

  def self.close_expired(connection, now)
    socket = connection.socket
    return true if socket.closed?
    return false if connection.waiting? || connection.deadline > now

    socket.close
    true
  end

  def self.accept_connection(listener, connections, build, origin, operations, dev_version, pool = nil)
    if pool
      fd = SocketHandoff.facet_receive_client_socket(listener.fileno)
      return if fd == -1
      if fd == -2
        pool.stop
        return
      end
      raise "Could not receive a client socket" if fd < 0

      client = TCPSocket.for_fd(fd)
    else
      client = listener.accept_nonblock(exception: false)
      return if client == :wait_readable
    end

    connection = Connection.new(client, build, origin, operations, dev_version, pool, Process.clock_gettime(Process::CLOCK_MONOTONIC))
    connections[client.fileno] = connection
    connection.read
  rescue Errno::ECONNABORTED, Errno::ECONNRESET
    # A peer can disconnect before the listener accepts it.
  end
end
