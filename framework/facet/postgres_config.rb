require "uri"

module Facet
  class PostgresConfig
    class AmbientServiceError < RuntimeError; end

    attr_reader :host, :port, :database, :user, :password, :sslmode, :sslrootcert

    def initialize(host, port, database, user, password, sslmode, sslrootcert)
      @host = host
      @port = port
      @database = database
      @user = user
      @password = password
      @sslmode = sslmode
      @sslrootcert = sslrootcert
    end

    def self.parse(url)
      begin
        uri = URI.parse(url)
        raise ArgumentError unless ["postgres", "postgresql"].include?(uri.scheme)
        raise ArgumentError if uri.fragment || !uri.host || uri.host.empty? || !uri.user || uri.user.empty?
        raise ArgumentError unless uri.path && uri.path.start_with?("/") && uri.path.length > 1 && !uri.path[1..-1].include?("/")
        host = decode(uri.host)
        host = host[1...-1] if host.start_with?("[") && host.end_with?("]")
        raise ArgumentError if host.empty? || host.include?(",") || host.include?("/")
        user = decode(uri.user)
        password = uri.password ? decode(uri.password) : nil
        database = decode(uri.path[1..-1])
        raise ArgumentError if database.include?("=") || database.start_with?("postgres://", "postgresql://")
        port = uri.port || 5432
        raise ArgumentError unless port > 0 && port <= 65535
        options = {}
        if uri.query
          uri.query.split("&", -1).each do |part|
            key, value = part.split("=", 2)
            raise ArgumentError unless value && ["sslmode", "sslrootcert"].include?(key) && !options.key?(key)
            options[key] = decode(value)
          end
        end
        mode = options["sslmode"] || "verify-full"
        root = options["sslrootcert"]
        raise ArgumentError unless mode == "verify-full" || mode == "disable"
        raise ArgumentError if root && (root.empty? || root == "system" || mode == "disable")
        new(host, port, database, user, password, mode, root)
      rescue StandardError
        raise ArgumentError, "Invalid PostgreSQL connection URL", cause: nil
      end
    end

    def root_certificate_pem
      return nil unless @sslrootcert

      bundle = File.binread(@sslrootcert)
      start = bundle.index(/^-----BEGIN CERTIFICATE-----[ \t]*\r?$/)
      # Auxiliary trusted PEM certificates carry flags that Spinel's loader cannot read.
      if !start || bundle.match?(/^-----BEGIN (?!CERTIFICATE-----[ \t]*\r?$)/)
        raise "PostgreSQL root certificates must be standard PEM"
      end

      # Start at the first certificate so OpenSSL cannot interpret the input as DER.
      bundle.byteslice(start, bundle.bytesize - start)
    end

    def self.decode(value)
      raise ArgumentError if value.match?(/%(?![0-9a-fA-F]{2})/)
      decoded = URI.decode_uri_component(value)
      raise ArgumentError if decoded.include?("\0")
      decoded
    end
  end
end
