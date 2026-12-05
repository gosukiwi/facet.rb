require "pg"
require "socket"
require "openssl"

module Facet
  module PostgresDriver
    def self.connect(config)
      transport = if config.sslmode == "disable"
        PgTransport.new(config.host, config.port)
      else
        PostgresTLSTransport.new(config.host, config.port, config.sslrootcert)
      end
      connected = false
      begin
        nonce = PgRand.sp_crypto_random_b64url(18)
        client = PostgresClient.new(transport, config.user, config.database, config.password.to_s, nonce)
        client.connect!
        connected = true
        client
      ensure
        transport.close unless connected
      end
    end
  end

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
      @empty_row_count += 1 if message.kind == "D" && message.body == "\0\0"
      message
    end
  end

  class PostgresTLSTransport
    def initialize(host, port, rootcert)
      store = OpenSSL::X509::Store.new
      if rootcert
        bundle = File.binread(rootcert)
        pem_start = bundle.index(/^-----BEGIN CERTIFICATE-----[ \t]*\r?$/)
        raise "PostgreSQL root certificates must be PEM" unless pem_start

        # Certificate.load also accepts DER. Pass only the PEM part of the file.
        pem = bundle.byteslice(pem_start, bundle.bytesize - pem_start)
        OpenSSL::X509::Certificate.load(pem).each { |cert| store.add_cert(cert) }
      else
        raise "Cannot load the system trust store" unless store.set_default_paths == 1
      end
      context = OpenSSL::SSL::SSLContext.new
      context.cert_store = store
      context.verify_mode = OpenSSL::SSL::VERIFY_PEER
      context.verify_hostname = true

      tcp = TCPSocket.new(host, port)
      ssl = nil
      connected = false
      begin
        # The PostgreSQL SSLRequest precedes the TLS handshake.
        write_bytes(tcp, [8, 80877103].pack("NN"))
        raise "PostgreSQL did not accept TLS" unless tcp.sysread(1) == "S"

        ssl = OpenSSL::SSL::SSLSocket.new(tcp, context)
        ssl.sync_close = true
        ssl.hostname = host
        ssl.connect
        @socket = ssl
        connected = true
      ensure
        unless connected
          ssl.close if ssl
          tcp.close unless tcp.closed?
        end
      end
    end

    def write(data)
      write_bytes(@socket, data)
    rescue StandardError
      close
      raise
    end

    def read_some(max)
      @socket.sysread(max) || ""
    end

    def close
      @socket.close
    end

    private

    def write_bytes(socket, data)
      offset = 0
      while offset < data.bytesize
        written = socket.syswrite(data.byteslice(offset, data.bytesize - offset))
        raise "PostgreSQL socket write failed" unless written > 0

        offset += written
      end
      offset
    end
  end
end
