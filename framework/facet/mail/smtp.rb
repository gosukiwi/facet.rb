require 'net/smtp'
require 'openssl'
require_relative '../mail'

module Facet
  module Mail
    class DeliveryError < StandardError
      attr_reader :kind, :smtp_status

      def initialize(kind, smtp_status = nil)
        @kind = kind
        @smtp_status = smtp_status
        message = "SMTP delivery failed (#{kind})"
        message += " with status #{smtp_status}" if smtp_status
        super(message)
      end
    end

    class SMTPDelivery
      PORTS = { starttls: 587, implicit_tls: 465, plain: 25 }.freeze
      private_constant :PORTS

      def self.from_env(prefix: 'SMTP_', env: ENV)
        port = env["#{prefix}PORT"]
        new(host: env.fetch("#{prefix}HOST"), port: port && Integer(port, 10),
            mode: env.fetch("#{prefix}MODE", 'starttls').to_sym,
            username: env["#{prefix}USERNAME"], password: env["#{prefix}PASSWORD"],
            ca_file: env["#{prefix}CA_FILE"])
      end

      def initialize(host:, port: nil, mode: :starttls, username: nil, password: nil,
                     auth: :plain, ca_file: nil, open_timeout: 10, read_timeout: 30)
        unless host.is_a?(String) && host.match?(/\A[a-zA-Z0-9.:-]+\z/)
          raise ArgumentError, 'SMTP requires a hostname or IP address'
        end

        @port = port || PORTS[mode]
        unless PORTS.key?(mode) && @port.is_a?(Integer) && @port.between?(1, 65_535)
          raise ArgumentError, 'Invalid SMTP mode or port'
        end
        unless %i[plain login].include?(auth) &&
               ((username.nil? && password.nil?) || (credential?(username) && credential?(password)))
          raise ArgumentError, 'SMTP requires both credentials and a supported authentication mechanism'
        end
        unless timeout?(open_timeout) && timeout?(read_timeout)
          raise ArgumentError, 'SMTP timeouts must be finite positive numbers'
        end
        if mode == :plain && (!['127.0.0.1', '::1'].include?(host) || username || ca_file)
          raise ArgumentError, 'Plain SMTP requires a literal loopback address without credentials or a CA file'
        end

        @host = host.dup.freeze
        @mode = mode
        @username = username.dup.freeze if username
        @password = password.dup.freeze if password
        @auth = auth
        @ca_file = File.expand_path(ca_file) if ca_file
        @open_timeout = open_timeout
        @read_timeout = read_timeout
        check_plain_environment
      end

      def deliver(message)
        check_plain_environment
        eml = message.to_eml
        from = message.from
        to = message.to

        smtp = Client.new(@host, @port, @mode, @mode == :plain ? nil : tls_context)
        smtp.open_timeout = @open_timeout
        smtp.read_timeout = @read_timeout
        begin
          smtp.start(user: @username, password: @password, authtype: @username && @auth) do |session|
            status = reply_status(session.send_message(eml, from, to))
            raise DeliveryError.new(:uncertain, status), cause: nil unless status == 250
          end
        rescue Net::SMTPError, OpenSSL::SSL::SSLError, SocketError, SystemCallError, IOError, Timeout::Error => e
          raise delivery_error(e, smtp.data_started), cause: nil
        end
        message
      end

      private

      def check_plain_environment
        return unless @mode == :plain && ![nil, 'development', 'test'].include?(ENV['FACET_ENV'])

        raise ArgumentError, 'Plain SMTP is available only in development and test'
      end

      def credential?(value)
        value.is_a?(String) && !value.empty? && !value.include?("\0")
      end

      def timeout?(value)
        (value.is_a?(Integer) || value.is_a?(Float)) && value.to_f.finite? && value > 0
      end

      def tls_context
        context = OpenSSL::SSL::SSLContext.new
        context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER, verify_hostname: true)
        if @ca_file
          bundle = File.binread(@ca_file)
          start = bundle.index(/^-----BEGIN CERTIFICATE-----[ \t]*\r?$/)
          if !start || bundle.match?(/^-----BEGIN (?!CERTIFICATE-----[ \t]*\r?$)/)
            raise OpenSSL::X509::CertificateError, 'Expected a PEM certificate bundle'
          end

          store = OpenSSL::X509::Store.new
          OpenSSL::X509::Certificate.load(bundle.byteslice(start, bundle.bytesize - start)).each do |cert|
            store.add_cert(cert)
          end
          context.cert_store = store
        end
        context
      rescue SystemCallError, IOError, OpenSSL::OpenSSLError
        raise DeliveryError.new(:permanent), cause: nil
      end

      def reply_status(response)
        status = response&.status
        return unless status && status.match?(/\A[2-5][0-9]{2}\z/)
        return unless response.string.match?(/\A(?:#{status}-[^\r\n]*\n)*#{status}(?: [^\r\n]*)?\n\z/)

        status.to_i
      end

      def delivery_error(error, data_started)
        code = reply_status(error.response) if error.is_a?(Net::SMTPError)
        kind = if code && code.between?(400, 499)
                 :temporary
               elsif code && code.between?(500, 599)
                 :permanent
               elsif data_started
                 :uncertain
               elsif error.is_a?(OpenSSL::SSL::SSLError) && error.message.end_with?('unexpected eof while reading')
                 # OpenSSL wraps a peer closing without close_notify in SSLError.
                 :temporary
               elsif error.is_a?(Net::SMTPError) || error.is_a?(OpenSSL::SSL::SSLError)
                 :permanent
               else
                 :temporary
               end
        DeliveryError.new(kind, code)
      end

      class Client < Net::SMTP
        attr_reader :data_started

        def initialize(host, port, mode, context)
          super(host, port, tls: mode == :implicit_tls, starttls: mode == :starttls ? :always : false)
          @verified_context = context
        end

        private

        def ssl_socket(socket, _context)
          # Use the verified context with both TLS modes on the pinned runtime.
          @tls_socket = Socket.new(socket, @verified_context)
        end

        def check_continue(response)
          super
          @data_started = true
        end

        def do_finish
          begin
            super
          ensure
            @tls_socket&.sysclose if RUBY_ENGINE == 'spinel'
          end
        rescue StandardError
          # QUIT and socket shutdown cannot change the result of the mail transaction.
          nil
        end

        if RUBY_ENGINE == 'spinel'
          def tcp_socket(address, port)
            TCPSocket.new(address, port, connect_timeout: open_timeout)
          rescue IO::TimeoutError
            raise Net::OpenTimeout
          end

          # Adapt the pinned OpenSSL socket only for Net::SMTP's buffered IO.
          class Socket < OpenSSL::SSL::SSLSocket
            def read_nonblock(maxlen, outbuf = nil, exception: true)
              result = super(maxlen, exception: exception)
              if result.is_a?(String) && outbuf
                outbuf.replace(result)
                return outbuf
              end
              result
            end

            def closed?
              to_io.closed?
            end

            def sysclose
              return super unless closed?
              return if @handle < 0

              # Net::SMTP can close the raw socket first if TLS session startup
              # fails. Release the native handle without writing to that fd.
              OpenSSL::Native.discard(@handle)
              @handle = -1
            end
          end
        else
          Socket = OpenSSL::SSL::SSLSocket
        end
        private_constant :Socket
      end
      private_constant :Client
    end
  end
end
