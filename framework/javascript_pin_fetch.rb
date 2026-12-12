# frozen_string_literal: true

require_relative 'facet/environment'

module Facet
  # Downloads pin data over HTTPS and verifies the JavaScript response type.
  module JavaScriptPinFetch
    CDN = 'https://cdn.jsdelivr.net/npm/'

    extend self

    def get(url, env: Environment.new)
      require 'net/http'
      require 'openssl'

      uri = URI(url)
      options = request_options(env)
      response = Net::HTTP.start(uri.host, uri.port, **options) do |http|
        http.get(uri.request_uri)
      end
      raise "Could not fetch #{url} (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)

      check_content_type(url, response.content_type)
      response.body
    end

    private

    def request_options(env)
      options = { use_ssl: true, open_timeout: 10, read_timeout: 15 }
      ca_file = fallback_ca_file(env)
      options[:ca_file] = ca_file if ca_file
      options
    end

    def fallback_ca_file(env)
      # A relocatable Ruby may outlive OpenSSL's compiled-in certificate path.
      return unless env.values_at('SSL_CERT_FILE', 'SSL_CERT_DIR').all?(&:nil?)
      return if File.file?(OpenSSL::X509::DEFAULT_CERT_FILE)

      %w[/etc/ssl/cert.pem /etc/ssl/certs/ca-certificates.crt].find { |path| File.file?(path) }
    end

    def check_content_type(url, content_type)
      types = %w[application/javascript text/javascript application/ecmascript text/ecmascript]
      return unless url.start_with?(CDN) && !types.include?(content_type)

      raise "Expected JavaScript at #{url}, got #{content_type.inspect}"
    end
  end
  private_constant :JavaScriptPinFetch
end
