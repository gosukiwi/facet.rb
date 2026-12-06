# frozen_string_literal: true

module HTTP
  # A single HTTP/1.1 request head and its declared framing.
  class RequestHead
    WRITE_METHODS = %w[POST PUT PATCH DELETE].freeze
    attr_reader :method, :target, :headers, :body_size, :error

    MAX_LINE = 8192
    MAX_HEADERS = 16_384
    MAX_BODY = 65_536

    FORM_MEDIA_TYPE = 'application/x-www-form-urlencoded'

    def initialize(text, origin, host)
      @method = ''
      @target = ''
      @headers = {}
      @body_size = 0
      lines = text.split("\r\n")
      @error = parse_request_line(lines.shift.to_s) || parse_headers(lines) || validate_headers(origin, host)
    end

    def keep_alive?
      return false if @error || !persistent_method?

      connection = @headers.fetch('connection', '')
      return true if connection.empty? || connection == 'keep-alive'
      return false if connection == 'close'

      connection.downcase.split(',').none? { |token| token.strip == 'close' }
    end

    private

    def parse_request_line(line)
      valid_request = valid_line?(line) && line.match?(%r{\A[!-~]+ /[!-~]* HTTP/1\.1\z})
      return Response.text('Bad request', 400) unless valid_request

      @method, @target = line.split(' ')
      nil
    end

    def parse_headers(lines)
      header_bytes = 0
      lines.each do |header|
        header_bytes += header.bytesize + 2
        return Response.text('Bad request', 400) if header_bytes > MAX_HEADERS || !add_header(header)
      end
      nil
    end

    def add_header(header)
      key, value = header.split(':', 2)
      return false unless value && valid_line?(header) && key.to_s.match?(/\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/)

      key = key.downcase
      return false if @headers.key?(key)

      @headers[key] = value.strip
      true
    end

    def write_method?
      WRITE_METHODS.include?(@method)
    end

    def persistent_method?
      @method == 'GET' || write_method?
    end

    def valid_line?(line)
      line.bytesize + 2 <= MAX_LINE && !line.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
    end

    def validate_headers(origin, host)
      return Response.text('Forbidden', 403) unless @headers['host'] == host
      return Response.text('Bad request', 400) if @headers.key?('transfer-encoding')
      return Response.text('Forbidden', 403) if write_method? && @headers['origin'] != origin

      error = validate_framing
      return error if error

      Response.text('Expectation failed', 417) if @headers.key?('expect')
    end

    def validate_framing
      length = @headers['content-length']
      valid_length = length&.match?(/\A[0-9]{1,6}\z/)
      size = valid_length ? length.to_i : 0
      form_required = form_required?(size)
      return Response.text('Unsupported media type', 415) if form_required && !form_media_type?
      return Response.text('Bad request', 400) if invalid_length?(length, form_required, valid_length)

      validate_size(size) if valid_length
    end

    def form_required?(size)
      write_method? && (@method != 'DELETE' || size.positive?)
    end

    def invalid_length?(length, form_required, valid_length)
      (length || form_required) && !valid_length
    end

    def form_media_type?
      media_type = @headers.fetch('content-type', '')
      return true if media_type == FORM_MEDIA_TYPE

      media_type.split(';', 2).first.to_s.strip.downcase == FORM_MEDIA_TYPE
    end

    def validate_size(size)
      @body_size = size
      return Response.text('Request too large', 413) if size > MAX_BODY

      Response.text('Bad request', 400) if !write_method? && size.positive?
    end
  end

  # Buffers incoming bytes and separates pipelined HTTP requests.
  class RequestBuffer
    def initialize(origin)
      @origin = origin
      @host = origin.delete_prefix('https://').delete_prefix('http://')
      @bytes = ''.b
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
        @head = RequestHead.new('', @origin, @host)
      end
      @head
    end

    def ready?(head)
      head.error || @bytes.bytesize >= head.body_size
    end

    def take_body(head)
      @head = nil
      return ''.b if head.body_size.zero?

      body = @bytes.byteslice(0, head.body_size)
      @bytes = @bytes.byteslice(head.body_size, @bytes.bytesize)
      body
    end
  end
end
