module HTTP
  # Each worker receives one request at a time on its inherited socket. Frames
  # contain a 32-bit size followed by a table of field lengths and raw bytes.
  class ProductionWorker
    FD = 3
    READY = "R"
    CHUNK_SIZE = 65_536

    attr_reader :pid, :socket

    def initialize(executable, args)
      socket, child = UNIXSocket.pair
      @socket = socket
      @ready = false
      @incoming = "".b
      @outgoing = "".b
      @sent = 0
      begin
        @pid = Process.spawn({"FACET_WORKER_FD" => FD.to_s}, [executable, executable], *args, FD => child, pgroup: true)
      rescue
        socket.close
        raise
      ensure
        child.close
      end
    end

    def ready?
      @ready
    end

    def writing?
      !@outgoing.empty?
    end

    def submit(method, target, accept, cookie, body)
      @outgoing = self.class.frame([method, target, accept, cookie, body])
      @sent = 0
    end

    def write
      count = @socket.write_nonblock(@outgoing.byteslice(@sent, CHUNK_SIZE), exception: false)
      return unless count.is_a?(Integer)

      @sent += count
      @outgoing = "".b if @sent == @outgoing.bytesize
    end

    def read
      chunk = @socket.read_nonblock(CHUNK_SIZE, exception: false)
      raise EOFError, "Worker socket closed" if chunk.nil?
      return unless chunk.is_a?(String)

      unless @ready
        raise IOError, "Worker sent invalid readiness marker" unless chunk == READY

        @ready = true
        return
      end

      @incoming << chunk
      return if @incoming.bytesize < 4

      size = @incoming.unpack1("N")
      return if @incoming.bytesize < size + 4

      fields = self.class.fields(@incoming.byteslice(4, size), 6)
      @incoming = "".b
      Response.new(fields[0].to_i, fields[1], fields[2], fields[3], fields[4], fields[5])
    end

    def self.run(build, operations)
      socket = UNIXSocket.for_fd(FD)
      socket.close_on_exec = true
      socket.write(READY)
      while (prefix = socket.read(4))
        raise EOFError, "Incomplete worker frame" unless prefix.bytesize == 4

        size = prefix.unpack1("N")
        data = socket.read(size)
        raise EOFError, "Incomplete worker frame" unless data && data.bytesize == size

        request = fields(data, 5)
        socket.write(dispatch(request, build, operations))
      end
    ensure
      socket&.close
    end

    def self.dispatch(request, build, operations)
      response = HTTP.dispatch_fields(request[0], request[1], request[2], request[3], request[4], build, operations)
      raise TypeError, "Invalid response status" unless response.code.is_a?(Integer) && (100..999).cover?(response.code)
      raise TypeError, "Invalid response body" unless response.body.is_a?(String)

      encode_response(response)
    rescue StandardError
      encode_response(Response.text("Internal server error", 500))
    end

    def self.encode_response(response)
      frame([response.code.to_s, response.type, response.body, response.location,
             response.set_cookie, response.cache_control])
    end

    def self.frame(values)
      lengths = values.map(&:bytesize)
      data = lengths.pack("N*")
      values.each { |value| data << value.b }
      [data.bytesize].pack("N") << data
    end

    def self.fields(data, count)
      offset = count * 4
      lengths = data.byteslice(0, offset).unpack("N*")
      lengths.map do |length|
        value = data.byteslice(offset, length)
        offset += length
        value
      end
    end
  end
end
