# frozen_string_literal: false

module HTTP
  # Waits for ready sockets and handles requests in connection order.
  class Server
    def initialize(listener, origin, dispatcher, pool = nil)
      @listener = listener
      @origin = origin
      @dispatcher = dispatcher
      @pool = pool
      @connections = {}
      @readers = []
      @writers = []
    end

    def run
      @listener_fd = @listener.fileno
      loop do
        prepare_selection
        break if stopping? && @connections.empty?

        process_ready(IO.select(@readers, @writers, nil, @pool ? 0.05 : 0.25))
      end
    ensure
      @connections.each_value do |connection|
        connection.socket.close unless connection.socket.closed?
      end
    end

    private

    def stopping?
      return false unless @pool

      @pool.stopping?
    end

    def prepare_selection
      now = clock
      @readers.clear
      @writers.clear
      update_pool(now) if @pool
      @connections.delete_if { |_fd, connection| select_connection(connection, now) }
      limit = @pool ? @pool.connection_limit : 128
      @readers << @listener if !@listener.closed? && @connections.size < limit
    end

    def update_pool(now)
      @pool.update(now)
      @listener.close if @pool.stopping? && !@listener.closed?
      @readers << @pool.reader
    end

    def select_connection(connection, now)
      return true if close_expired(connection, now)
      return false if connection.waiting?

      socket = connection.socket
      return close_socket(socket) if !connection.writing? && stopping?

      (connection.writing? ? @writers : @readers) << socket
      false
    end

    def process_ready(ready)
      return unless ready

      ready[1].each do |socket|
        connection = ready_connection(socket.fileno)
        connection&.write
      end
      ready[0].each { |socket| read_ready(socket.fileno) }
    end

    def read_ready(descriptor)
      if @pool && descriptor == @pool.reader.fileno
        @pool.complete
      elsif !stopping?
        descriptor == @listener_fd ? accept_connection : ready_connection(descriptor)&.read
      end
    end

    def ready_connection(descriptor)
      connection = @connections.fetch(descriptor)
      return connection unless close_expired(connection, clock)

      @connections.delete(descriptor)
      nil
    end

    def close_expired(connection, now)
      socket = connection.socket
      return true if socket.closed?
      return false if connection.waiting? || connection.deadline > now

      close_socket(socket)
    end

    def close_socket(socket)
      socket.close
      true
    end

    def accept_connection
      client = @pool ? receive_client : @listener.accept_nonblock(exception: false)
      return if client.nil? || client == :wait_readable

      connection = Connection.new(client, @origin, @dispatcher, @pool, clock)
      @connections[client.fileno] = connection
      connection.read
    rescue Errno::ECONNABORTED, Errno::ECONNRESET
      # A peer can disconnect before the listener accepts it.
    end

    def receive_client
      fd = SocketHandoff.facet_receive_client_socket(@listener_fd)
      return if fd == -1

      if fd == -2
        @pool.stop
        return
      end

      raise 'Could not receive a client socket' if fd.negative?

      TCPSocket.for_fd(fd)
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
