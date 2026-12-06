# frozen_string_literal: false

require 'uri'

module Facet
  # Validates the PostgreSQL URL and its TLS settings.
  class PostgresConfig
    class AmbientServiceError < RuntimeError; end

    attr_reader :host, :port, :database, :user, :password, :sslmode, :sslrootcert

    def initialize(host, port, database, credentials, tls)
      @host = host
      @port = port
      @database = database
      @user, @password = credentials
      @sslmode, @sslrootcert = tls
    end

    def self.parse(url)
      uri = URI.parse(url)
      validate_uri(uri)
      credentials = decode_credentials(uri)
      new(parse_host(uri.host), parse_port(uri.port), parse_database(uri.path), credentials, parse_tls(uri.query))
    rescue StandardError
      raise ArgumentError, 'Invalid PostgreSQL connection URL', cause: nil
    end

    def self.validate_uri(uri)
      raise ArgumentError unless %w[postgres postgresql].include?(uri.scheme) && !uri.fragment
    end
    private_class_method :validate_uri

    def self.decode_credentials(uri)
      user = uri.user
      raise ArgumentError if user.nil? || user.empty?

      [decode(user), decode_password(uri.password)]
    end
    private_class_method :decode_credentials

    def self.parse_host(raw_host)
      raise ArgumentError if raw_host.nil? || raw_host.empty?

      host = decode(raw_host)
      host = host[1...-1] if host.start_with?('[') && host.end_with?(']')
      raise ArgumentError if host.empty? || host.match?(%r{[,/]})

      host
    end
    private_class_method :parse_host

    def self.parse_port(raw_port)
      port = raw_port || 5432
      raise ArgumentError unless port.positive? && port <= 65_535

      port
    end
    private_class_method :parse_port

    def self.parse_database(path)
      raise ArgumentError unless path&.start_with?('/')

      name = path[1..]
      raise ArgumentError if name.empty? || name.include?('/')

      database = decode(name)
      raise ArgumentError if database.include?('=') || database.start_with?('postgres://', 'postgresql://')

      database
    end
    private_class_method :parse_database

    def self.decode_password(password)
      decode(password) unless password.nil?
    end
    private_class_method :decode_password

    def self.tls_options(query)
      options = {}
      query&.split('&', -1)&.each do |part|
        key, value = part.split('=', 2)
        raise ArgumentError unless value && %w[sslmode sslrootcert].include?(key) && !options.key?(key)

        options[key] = decode(value)
      end
      options
    end
    private_class_method :tls_options

    def self.parse_tls(query)
      options = tls_options(query)
      mode = options['sslmode'] || 'verify-full'
      root = options['sslrootcert']
      raise ArgumentError unless %w[verify-full disable].include?(mode)
      raise ArgumentError if root && (root.empty? || root == 'system' || mode == 'disable')

      [mode, root]
    end
    private_class_method :parse_tls

    def root_certificate_pem
      return nil unless @sslrootcert

      bundle = File.binread(@sslrootcert)
      start = bundle.index(/^-----BEGIN CERTIFICATE-----[ \t]*\r?$/)
      # Auxiliary trusted PEM certificates carry flags that Spinel's loader cannot read.
      if !start || bundle.match?(/^-----BEGIN (?!CERTIFICATE-----[ \t]*\r?$)/)
        raise 'PostgreSQL root certificates must be standard PEM'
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
