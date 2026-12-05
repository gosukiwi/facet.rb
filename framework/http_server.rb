module HTTP
  class Connection
    TIMEOUT = 5.0
    MAX_REQUESTS = 1000

    attr_reader :socket, :deadline

    def initialize(socket, build, origin, operations, dev_version, supervisor, now)
      @socket = socket
      @build = build
      @origin = origin
      @operations = operations
      @dev_version = dev_version
      @supervisor = supervisor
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

      if @closing || (@supervisor && @supervisor.stopping?)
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
      puts "request status=#{response.code}" if @supervisor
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
      if @supervisor
        @waiting = true
        @supervisor.schedule(self, head, body)
      else
        finish(HTTP.dispatch(head, body, @build, @operations, @dev_version))
      end
    rescue StandardError => error
      # A broken worker channel belongs to the supervisor's failure handling.
      raise if @supervisor

      warn(error.message)
      queue(Response.text("Internal server error", 500), false, "")
    end

    def queue(response, keep_alive, method)
      @closing = !keep_alive
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      @output = HTTP.response_head(response, keep_alive).b
      @output << response.body.b if method != "HEAD" && HTTP.response_has_body?(response)
    end
  end

  def self.serve(listener, build, origin, operations, dev_version, supervisor = nil)
    connections = {}
    listener_fd = listener.fileno
    readers = []
    writers = []
    loop do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      readers.clear
      writers.clear
      if supervisor
        supervisor.update(now)
        listener.close if supervisor.stopping? && !listener.closed?
        supervisor.watch(readers, writers)
      end
      connections.delete_if do |_fd, connection|
        socket = connection.socket
        if close_expired(connection, now)
          true
        elsif connection.waiting?
          false
        elsif supervisor && supervisor.stopping? && !connection.writing?
          socket.close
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
      if supervisor
        break if supervisor.drained?(now, connections.empty?)
        readers << listener if supervisor.accepting? && connections.size < supervisor.connection_limit
      elsif connections.size < 128
        readers << listener
      end

      ready = IO.select(readers, writers, nil, supervisor ? 0.05 : 0.25)
      next if ready.nil?

      ready[1].each do |socket|
        fd = socket.fileno
        if supervisor && supervisor.worker_socket?(fd)
          supervisor.write(fd)
          next
        end
        connection = connections.fetch(fd)
        if close_expired(connection, Process.clock_gettime(Process::CLOCK_MONOTONIC))
          connections.delete(fd)
        else
          connection.write
        end
      end
      ready[0].each do |socket|
        fd = socket.fileno
        if supervisor && supervisor.worker_socket?(fd)
          supervisor.read(fd)
        elsif supervisor && supervisor.stopping?
          next
        elsif fd == listener_fd
          accept_connection(listener, connections, build, origin, operations, dev_version, supervisor)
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

  def self.accept_connection(listener, connections, build, origin, operations, dev_version, supervisor = nil)
    client = listener.accept_nonblock(exception: false)
    return if client == :wait_readable

    connection = Connection.new(client, build, origin, operations, dev_version, supervisor, Process.clock_gettime(Process::CLOCK_MONOTONIC))
    connections[client.fileno] = connection
    connection.read
  rescue Errno::ECONNABORTED, Errno::ECONNRESET
    # A peer can disconnect before the listener accepts it.
  end
end
