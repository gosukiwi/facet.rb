# frozen_string_literal: true

require 'net/smtp'
require 'openssl'
require_relative '../environment'
require_relative '../mail'
require_relative 'smtp_settings'

module Facet
  module Mail
    # Preserves the delivery stage and server status of a mail failure.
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

    # Delivers messages through an SMTP server.
    class SMTPDelivery
      def self.from_env(prefix: 'SMTP_', env: Facet::Environment.new)
        port = env["#{prefix}PORT"]
        new(host: env.fetch("#{prefix}HOST"), port: port && Integer(port, 10),
            mode: env.fetch("#{prefix}MODE", 'starttls').to_sym,
            username: env["#{prefix}USERNAME"], password: env["#{prefix}PASSWORD"],
            ca_file: env["#{prefix}CA_FILE"], env: env)
      end

      def initialize(host:, port: nil, mode: :starttls, **options)
        @settings = SMTPSettings.new(host, port, mode, options)
        @settings.check_plain_environment
      end

      def deliver(message)
        @settings.check_plain_environment
        eml = message.to_eml
        from = message.from
        to = message.to

        send_message(open_client, eml, from, to)
        message
      end

      private

      def open_client
        smtp = Client.new(@settings.host, @settings.port, @settings.mode, tls_context)
        smtp.open_timeout = @settings.open_timeout
        smtp.read_timeout = @settings.read_timeout
        smtp
      end

      def send_message(smtp, eml, from, to)
        username = @settings.username
        smtp.start(user: username, password: @settings.password, authtype: username && @settings.auth) do |session|
          status = reply_status(session.send_message(eml, from, to))
          raise DeliveryError.new(:uncertain, status), cause: nil unless status == 250
        end
      rescue Net::SMTPError, OpenSSL::SSL::SSLError, SocketError, SystemCallError, IOError, Timeout::Error => e
        raise delivery_error(e, smtp.data_started), cause: nil
      end

      def tls_context
        return nil if @settings.mode == :plain

        context = OpenSSL::SSL::SSLContext.new
        context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER, verify_hostname: true)
        ca_file = @settings.ca_file
        context.cert_store = certificate_store(ca_file) if ca_file
        context
      rescue SystemCallError, IOError, OpenSSL::OpenSSLError
        raise DeliveryError.new(:permanent), cause: nil
      end

      def certificate_store(ca_file)
        bundle = File.binread(ca_file)
        start = bundle.index(/^-----BEGIN CERTIFICATE-----[ \t]*\r?$/)
        if !start || bundle.match?(/^-----BEGIN (?!CERTIFICATE-----[ \t]*\r?$)/)
          raise OpenSSL::X509::CertificateError, 'Expected a PEM certificate bundle'
        end

        store = OpenSSL::X509::Store.new
        OpenSSL::X509::Certificate.load(bundle.byteslice(start, bundle.bytesize - start)).each do |cert|
          store.add_cert(cert)
        end
        store
      end

      def reply_status(response)
        status = response&.status
        return unless status&.match?(/\A[2-5][0-9]{2}\z/)
        return unless response.string.match?(/\A(?:#{status}-[^\r\n]*\n)*#{status}(?: [^\r\n]*)?\n\z/)

        status.to_i
      end

      def delivery_error(error, data_started)
        code = reply_status(error.response) if error.is_a?(Net::SMTPError)
        DeliveryError.new(failure_kind(error, code, data_started), code)
      end

      def failure_kind(error, code, data_started)
        return :temporary if code&.between?(400, 499)
        return :permanent if code&.between?(500, 599)
        return :uncertain if data_started
        return :permanent if permanent_connection_error?(error)

        :temporary
      end

      def permanent_connection_error?(error)
        return true if error.is_a?(Net::SMTPError)

        # OpenSSL wraps a peer closing without close_notify in SSLError.
        error.is_a?(OpenSSL::SSL::SSLError) && !error.message.end_with?('unexpected eof while reading')
      end

      # Exposes the SMTP delivery stages needed to report actionable failures.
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
              return if @handle.negative?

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
