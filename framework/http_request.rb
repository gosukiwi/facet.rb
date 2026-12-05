module HTTP
  # A single HTTP/1.1 request head and its declared framing.
  class RequestHead
    attr_reader :method, :target, :headers, :body_size, :error

    MAX_LINE = 8192
    MAX_HEADERS = 16_384
    MAX_BODY = 65_536

    def initialize(text, origin)
      @method = ""
      @target = ""
      @headers = {}
      @body_size = 0
      @error = nil

      lines = text.split("\r\n")
      line = lines.shift.to_s
      request = line.split(" ")
      unless valid_line?(line) && line.match?(%r{\A[!-~]+ /[!-~]* HTTP/1\.1\z})
        @error = Response.text("Bad request", 400)
        return
      end
      @method, @target = request

      header_bytes = 0
      lines.each do |header|
        header_bytes += header.bytesize + 2
        key, value = header.split(":", 2)
        unless valid_line?(header) && header_bytes <= MAX_HEADERS &&
               key.to_s.match?(/\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/) && value
          @error = Response.text("Bad request", 400)
          return
        end
        key = key.downcase
        if @headers.key?(key)
          @error = Response.text("Bad request", 400)
          return
        end
        @headers[key] = value.strip
      end

      @error = validate_headers(origin)
    end

    def keep_alive?
      return false if @error || (@method != "GET" && @method != "POST")

      !@headers.fetch("connection", "").downcase.split(",").any? { |token| token.strip == "close" }
    end

    private

    def valid_line?(line)
      line.bytesize + 2 <= MAX_LINE && !line.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
    end

    def validate_headers(origin)
      host = origin.delete_prefix("https://").delete_prefix("http://")
      return Response.text("Forbidden", 403) unless @headers["host"] == host
      return Response.text("Bad request", 400) if @headers.key?("transfer-encoding")

      length = @headers.fetch("content-length", @method == "POST" ? "" : "0")
      if @method == "POST"
        return Response.text("Forbidden", 403) unless @headers["origin"] == origin
        media_type = @headers.fetch("content-type", "").split(";", 2).first.to_s.strip.downcase
        return Response.text("Unsupported media type", 415) unless media_type == "application/x-www-form-urlencoded"
      end
      return Response.text("Bad request", 400) unless length.match?(/\A[0-9]{1,6}\z/)

      @body_size = length.to_i
      return Response.text("Request too large", 413) if @body_size > MAX_BODY
      return Response.text("Bad request", 400) if @method != "POST" && @body_size > 0
      return Response.text("Expectation failed", 417) if @headers.key?("expect")

      nil
    end
  end

  class RequestBuffer
    def initialize(origin)
      @origin = origin
      @bytes = "".b
      @head = nil
    end

    def append(bytes)
      @bytes += bytes.b
    end

    def empty?
      @bytes.empty? && @head.nil?
    end

    # The caller owns processing one response at a time. Leave any following
    # request in the buffer until that response has been sent.
    def next_head
      return @head if @head

      boundary = @bytes.index("\r\n\r\n")
      if boundary
        @head = RequestHead.new(@bytes.byteslice(0, boundary), @origin)
        @bytes = @bytes.byteslice(boundary + 4, @bytes.bytesize)
      elsif @bytes.bytesize > RequestHead::MAX_LINE + RequestHead::MAX_HEADERS + 2
        @head = RequestHead.new("", @origin)
      end
      @head
    end

    def ready?(head)
      head.error || @bytes.bytesize >= head.body_size
    end

    def take_body(head)
      body = @bytes.byteslice(0, head.body_size)
      @bytes = @bytes.byteslice(head.body_size, @bytes.bytesize)
      @head = nil
      body
    end
  end
end
