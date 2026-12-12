# frozen_string_literal: true

require_relative '../environment'

module Facet
  module Mail
    # Validates and snapshots the settings used to open SMTP connections.
    class SMTPSettings
      PORTS = { starttls: 587, implicit_tls: 465, plain: 25 }.freeze
      OPTIONS = %i[username password auth ca_file open_timeout read_timeout env].freeze
      private_constant :PORTS, :OPTIONS

      attr_reader :host, :port, :mode, :username, :password, :auth, :ca_file, :open_timeout, :read_timeout

      def initialize(host, port, mode, options)
        unknown = options.keys - OPTIONS
        raise ArgumentError, "Unknown SMTP option: #{unknown.first}" unless unknown.empty?

        assign_endpoint(host, port, mode)
        assign_credentials(options)
        assign_timeouts(options)
        assign_ca_file(options[:ca_file])
        @env = options.fetch(:env, Facet::Environment.new)
      end

      def check_plain_environment
        return unless @mode == :plain && ![nil, 'development', 'test'].include?(@env['FACET_ENV'])

        raise ArgumentError, 'Plain SMTP is available only in development and test'
      end

      private

      def assign_endpoint(host, port, mode)
        unless host.is_a?(String) && host.match?(/\A[a-zA-Z0-9.:-]+\z/)
          raise ArgumentError, 'SMTP requires a hostname or IP address'
        end

        @port = port || PORTS[mode]
        unless PORTS.key?(mode) && @port.is_a?(Integer) && @port.between?(1, 65_535)
          raise ArgumentError, 'Invalid SMTP mode or port'
        end

        @host = host.dup.freeze
        @mode = mode
      end

      def assign_credentials(options)
        username = options[:username]
        password = options[:password]
        @auth = options.fetch(:auth, :plain)
        unless %i[plain login].include?(@auth) && credentials?(username, password)
          raise ArgumentError, 'SMTP requires both credentials and a supported authentication mechanism'
        end

        @username = username&.dup&.freeze
        @password = password&.dup&.freeze
      end

      def credentials?(username, password)
        (username.nil? && password.nil?) || (credential?(username) && credential?(password))
      end

      def credential?(value)
        value.is_a?(String) && !value.empty? && !value.include?("\0")
      end

      def assign_timeouts(options)
        @open_timeout = options.fetch(:open_timeout, 10)
        @read_timeout = options.fetch(:read_timeout, 30)
        return if timeout?(@open_timeout) && timeout?(@read_timeout)

        raise ArgumentError, 'SMTP timeouts must be finite positive numbers'
      end

      def timeout?(value)
        (value.is_a?(Integer) || value.is_a?(Float)) && value.to_f.finite? && value.positive?
      end

      def assign_ca_file(ca_file)
        if @mode == :plain && (!['127.0.0.1', '::1'].include?(@host) || @username || ca_file)
          raise ArgumentError, 'Plain SMTP requires a literal loopback address without credentials or a CA file'
        end

        @ca_file = File.expand_path(ca_file) if ca_file
      end
    end
  end
end
