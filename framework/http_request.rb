module HTTP
  # A single HTTP/1.1 request head and its declared framing.
  class RequestHead
    WRITE_METHODS = %w[POST PUT PATCH DELETE].freeze
    attr_reader :method, :target, :headers, :body_size, :error

    MAX_LINE = 8192
    MAX_HEADERS = 16_384
    MAX_BODY = 65_536

    def initialize(text, origin, host)
      @method = ""
      @target = ""
      @headers = {}
      @body_size = 0
      @error = nil

      lines = text.split("\r\n")
      line = lines.shift.to_s
      unless valid_line?(line) && line.match?(%r{\A[!-~]+ /[!-~]* HTTP/1\.1\z})
        @error = Response.text("Bad request", 400)
        return
      end
      @method, @target = line.split(" ")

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

      @error = validate_headers(origin, host)
    end

    def keep_alive?
      return false if @error || (@method != "GET" && !WRITE_METHODS.include?(@method))

      connection = @headers.fetch("connection", "")
      return true if connection.empty? || connection == "keep-alive"
      return false if connection == "close"

      !connection.downcase.split(",").any? { |token| token.strip == "close" }
    end

    private

    def valid_line?(line)
      line.bytesize + 2 <= MAX_LINE && !line.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
    end

    def validate_headers(origin, host)
      return Response.text("Forbidden", 403) unless @headers["host"] == host
      return Response.text("Bad request", 400) if @headers.key?("transfer-encoding")

      length = @headers["content-length"]
      if WRITE_METHODS.include?(@method)
        return Response.text("Forbidden", 403) unless @headers["origin"] == origin
      end
      form_required = %w[POST PUT PATCH].include?(@method) ||
                      (@method == "DELETE" && length && length.match?(/\A[0-9]{1,6}\z/) && length.to_i > 0)
      if form_required
        media_type = @headers.fetch("content-type", "")
        if media_type != "application/x-www-form-urlencoded"
          media_type = media_type.split(";", 2).first.to_s.strip.downcase
          return Response.text("Unsupported media type", 415) unless media_type == "application/x-www-form-urlencoded"
        end
        return Response.text("Bad request", 400) unless length
      end
      if length
        return Response.text("Bad request", 400) unless length.match?(/\A[0-9]{1,6}\z/)

        @body_size = length.to_i
        return Response.text("Request too large", 413) if @body_size > MAX_BODY
        return Response.text("Bad request", 400) if !WRITE_METHODS.include?(@method) && @body_size > 0
      end
      return Response.text("Expectation failed", 417) if @headers.key?("expect")

      nil
    end
  end

  class RequestBuffer
    def initialize(origin)
      @origin = origin
      @host = origin.delete_prefix("https://").delete_prefix("http://")
      @bytes = "".b
      @head = nil
    end

    def append(bytes)
      if @bytes.empty?
        @bytes = bytes.b
      else
        @bytes << bytes.b
      end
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
        @head = RequestHead.new(@bytes.byteslice(0, boundary), @origin, @host)
        @bytes = @bytes.byteslice(boundary + 4, @bytes.bytesize)
      elsif @bytes.bytesize > RequestHead::MAX_LINE + RequestHead::MAX_HEADERS + 2
        @head = RequestHead.new("", @origin, @host)
      end
      @head
    end

    def ready?(head)
      head.error || @bytes.bytesize >= head.body_size
    end

    def take_body(head)
      @head = nil
      return "".b if head.body_size.zero?

      body = @bytes.byteslice(0, head.body_size)
      @bytes = @bytes.byteslice(head.body_size, @bytes.bytesize)
      body
    end
  end
end
