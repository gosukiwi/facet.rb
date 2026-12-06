# frozen_string_literal: false

# Serves HTTP connections and schedules the configured handlers.
module HTTP
  # Tracks input, output, and readiness for one HTTP connection.
  class Connection
    TIMEOUT = 5.0
    MAX_REQUESTS = 1000

    attr_reader :socket, :deadline

    # Carries the completed request head while its handler and response are pending.
    class RequestContext
      attr_reader :method, :report

      def initialize(head, received_at, request_count)
        @method = head.method
        @report = RequestReport.new(@method, received_at, head.error) unless @method.empty?
        @keep_alive = head.keep_alive? && request_count < MAX_REQUESTS
      end

      def keep_alive?
        @keep_alive
      end
    end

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

    def stopping?
      return false unless @pool

      @pool.stopping?
    end
    private :stopping?

    def writing?
      @output.pending?
    end

    def waiting?
      @waiting
    end

    def report
      @request&.report
    end

    def read
      bytes = @socket.read_nonblock(8192, exception: false)
      return handle_eof if bytes.nil?

      accept_bytes(bytes) if bytes.is_a?(String)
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
      request_report = report
      request_report&.response_ready
      keep_alive = !close && @request&.keep_alive? && response.code >= 200
      queue(response, keep_alive, @request&.method)
      request_report&.complete(response.code, error)
      @request = nil
    end

    private

    def reset_response
      @output = ResponseStream.new
      @waiting = false
      @request = nil
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def handle_eof
      return @socket.close if @input.empty?

      queue(Response.text('Bad request', 400), false, '')
      write
    end

    def accept_bytes(bytes)
      @received_at = clock
      @deadline = @received_at + TIMEOUT if @input.empty? && !bytes.empty?
      @input.append(bytes)
      prepare
      write if writing?
    end

    def complete_write
      return @socket.close if @output.closing || stopping?

      reset_response
      @deadline = clock + TIMEOUT
      prepare
    end

    def prepare
      head = @input.next_head
      return unless head && @input.ready?(head)

      @requests += 1
      @request = RequestContext.new(head, @received_at, @requests)
      return finish(head.error) if head.error

      dispatch(head, @input.take_body(head))
    rescue StandardError, ScriptError => e
      # Production handlers contain route errors in their own thread.
      raise if @pool

      finish(HTTP.error_response(head), close: true, error: e)
    end

    def dispatch(head, body)
      return finish(@dispatcher.dispatch(head, body, report)) unless @pool

      @waiting = true
      @pool.schedule(self, head, body)
    end

    def queue(response, keep_alive, method)
      @deadline = clock + TIMEOUT
      head = HTTP.response_head(response, keep_alive, secure_cookies: @secure_cookies, request_id: report&.id)
      head << response.body.b if method != 'HEAD' && Response.body_allowed?(response)
      @output = ResponseStream.new(head, closing: !keep_alive)
    end
  end

  # Sends a queued byte buffer in bounded nonblocking writes.
  class ResponseStream
    WRITE_SIZE = 65_536

    attr_reader :closing

    def initialize(bytes = ''.b, closing: false)
      @bytes = bytes
      @closing = closing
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
