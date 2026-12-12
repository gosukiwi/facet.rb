# frozen_string_literal: true

require 'pg'
require 'socket'
require 'openssl'

module Facet
  # Adapts the installed PostgreSQL client to the framework database interface.
  module PostgresDriver
    def self.connect(config, env: nil) # rubocop:disable Lint/UnusedMethodArgument
      transport = open_transport(config)
      connected = false
      nonce = PgRand.sp_crypto_random_b64url(18)
      client = PostgresClient.new(transport, config.user, config.database, config.password.to_s, nonce)
      client.connect!
      connected = true
      client
    ensure
      transport&.close unless connected
    end

    def self.open_transport(config)
      if config.sslmode == 'disable'
        PgTransport.new(config.host, config.port)
      else
        PostgresTLSTransport.new(config.host, config.port, config.root_certificate_pem)
      end
    end
    private_class_method :open_transport

    def self.row_count(connection, result)
      result.nfields.zero? ? connection.empty_row_count : result.ntuples
    end
  end

  # Opens PostgreSQL connections using Spinel transport primitives.
  class PostgresClient < PgClientCore
    attr_reader :empty_row_count

    def initialize(transport, user, database, password, nonce)
      super(transport, user, database, password, nonce)
      @empty_row_count = 0
    end

    def exec_params(sql, params)
      @empty_row_count = 0
      super(sql, params)
    end

    def read_msg
      message = super
      # spinel-pg 0.2.0 loses DataRow counts when no column values are stored.
      # A DataRow containing just the two-byte zero column count is an empty row.
      @empty_row_count += 1 if message.kind == 'D' && message.body == "\0\0"
      message
    end
  end

  # Wraps a PostgreSQL socket in a TLS session with hostname verification.
  class PostgresTLSTransport
    def initialize(host, port, root_pem)
      context = tls_context(root_pem)
      tcp = TCPSocket.new(host, port)
      request_tls(tcp)
      @socket = connect_tls(tcp, context, host)
    ensure
      tcp.close if tcp && !@socket && !tcp.closed?
    end

    def write(data)
      write_bytes(@socket, data)
    rescue StandardError
      close
      raise
    end

    def read_some(max)
      @socket.sysread(max) || +''
    end

    def close
      @socket.close
    end

    private

    def tls_context(root_pem)
      context = OpenSSL::SSL::SSLContext.new
      context.cert_store = certificate_store(root_pem)
      context.verify_mode = OpenSSL::SSL::VERIFY_PEER
      context.verify_hostname = true
      context
    end

    def certificate_store(root_pem)
      store = OpenSSL::X509::Store.new
      if root_pem
        OpenSSL::X509::Certificate.load(root_pem).each { |cert| store.add_cert(cert) }
      elsif store.set_default_paths != 1
        raise 'Cannot load the system trust store'
      end
      store
    end

    def request_tls(tcp)
      # The PostgreSQL SSLRequest precedes the TLS handshake.
      write_bytes(tcp, [8, 80_877_103].pack('NN'))
      raise 'PostgreSQL did not accept TLS' unless tcp.sysread(1) == 'S'
    end

    def connect_tls(tcp, context, host)
      ssl = OpenSSL::SSL::SSLSocket.new(tcp, context)
      ssl.sync_close = true
      ssl.hostname = host
      ssl.connect
      ssl
    rescue StandardError
      ssl&.close
      raise
    end

    def write_bytes(socket, data)
      offset = 0
      while offset < data.bytesize
        written = socket.syswrite(data.byteslice(offset, data.bytesize - offset))
        raise 'PostgreSQL socket write failed' unless written.positive?

        offset += written
      end
      offset
    end
  end
end
