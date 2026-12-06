# frozen_string_literal: false

# Serves HTTP connections and schedules the configured handlers.
module HTTP
  # Tracks input, output, and readiness for one HTTP connection.
  class Connection
    TIMEOUT = 5.0
    MAX_REQUESTS = 1000

    attr_reader :socket, :deadline, :report

    def initialize(socket, origin, dispatcher, pool, now)
      @socket = socket
      @secure_cookies = origin.start_with?('https://')
      @dispatcher = dispatcher
      @pool = pool
      @input = RequestBuffer.new(origin)
      @requests = 0
      @received_at = now
      @deadline = now + TIMEOUT
      reset_response
    end

    def writing?
      @output.pending?
    end

    def waiting?
      @waiting
    end

    def read
      bytes = @socket.read_nonblock(8192, exception: false)
      if bytes.nil?
        handle_eof
      elsif bytes.is_a?(String)
        accept_bytes(bytes)
      end
    rescue IOError, SystemCallError
      @socket.close
    end

    def write
      complete_write if @output.write(@socket)
    rescue IOError, SystemCallError
      @socket.close
    end

    def finish(response, close: false, error: nil)
      @waiting = false
      @report&.response_ready
      queue(response, !close && @keep_alive && response.code >= 200, @method)
      @report&.complete(response.code, error)
      @report = nil
    end

    private

    def reset_response
      @output = ResponseStream.new
      @closing = false
      @waiting = false
      @method = ''
      @report = nil
      @keep_alive = false
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def handle_eof
      if @input.empty?
        @socket.close
      else
        queue(Response.text('Bad request', 400), false, '')
        write
      end
    end

    def accept_bytes(bytes)
      @received_at = clock
      @deadline = @received_at + TIMEOUT if @input.empty? && !bytes.empty?
      @input.append(bytes)
      prepare
      write if writing?
    end

    def complete_write
      if @closing || @pool&.stopping?
        @socket.close
      else
        reset_response
        @deadline = clock + TIMEOUT
        prepare
      end
    end

    def prepare
      head = @input.next_head
      return unless head && @input.ready?(head)

      prepare_report(head)
      return finish(head.error) if head.error

      dispatch(head, @input.take_body(head))
    rescue StandardError, ScriptError => e
      # Production handlers contain route errors in their own thread.
      raise if @pool

      finish(HTTP.error_response(head), close: true, error: e)
    end

    def prepare_report(head)
      @requests += 1
      @method = head.method
      @report = RequestReport.new(@method, @received_at, head.error) unless @method.empty?
      @keep_alive = head.keep_alive? && @requests < MAX_REQUESTS
    end

    def dispatch(head, body)
      if @pool
        @waiting = true
        @pool.schedule(self, head, body)
      else
        finish(@dispatcher.dispatch(head, body, @report))
      end
    end

    def queue(response, keep_alive, method)
      @closing = !keep_alive
      @deadline = clock + TIMEOUT
      head = HTTP.response_head(response, keep_alive, secure_cookies: @secure_cookies, request_id: @report&.id)
      head << response.body.b if method != 'HEAD' && Response.body_allowed?(response)
      @output = ResponseStream.new(head)
    end
  end

  # Sends a queued byte buffer in bounded nonblocking writes.
  class ResponseStream
    WRITE_SIZE = 65_536

    def initialize(bytes = ''.b)
      @bytes = bytes
      @sent = 0
    end

    def pending?
      !@bytes.empty?
    end

    def write(socket)
      written = socket.write_nonblock(chunk, exception: false)
      return false unless written.is_a?(Integer)

      @sent += written
      @sent >= @bytes.bytesize
    end

    private

    def chunk
      return @bytes if @sent.zero? && @bytes.bytesize <= WRITE_SIZE

      @bytes.byteslice(@sent, WRITE_SIZE)
    end
  end

  def self.serve(listener, build, origin, operations, dev_version)
    Server.new(listener, origin, Dispatcher.new(build, operations, dev_version)).run
  end
end
