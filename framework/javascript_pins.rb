# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'tempfile'
require 'uri'

module Facet
  # Manages the pinned browser modules in an app’s import map.
  class JavaScriptPins
    PATH = 'config/javascript.json'
    CDN = 'https://cdn.jsdelivr.net/npm/'
    PACKAGE_PART = /[a-z0-9][a-z0-9._-]*/
    PACKAGE = %r{\A(?:@#{PACKAGE_PART}/)?#{PACKAGE_PART}\z}
    PATH_SEGMENT = /\A[A-Za-z0-9._~-]+\z/
    NUMBER = /(?:0|[1-9][0-9]*)/
    PRERELEASE_PART = /(?:#{NUMBER}|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)/
    PRERELEASE = /(?:-#{PRERELEASE_PART}(?:\.#{PRERELEASE_PART})*)?/
    BUILD = /(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/
    VERSION = /\A#{NUMBER}\.#{NUMBER}\.#{NUMBER}#{PRERELEASE}#{BUILD}\z/
    PARTIAL_NUMBER = /(?:#{NUMBER}|[xX*])/
    PARTIAL = /v?#{PARTIAL_NUMBER}(?:\.#{PARTIAL_NUMBER}(?:\.#{PARTIAL_NUMBER}#{PRERELEASE}#{BUILD})?)?/
    COMPARATOR = /(?:(?:[<>]=?|=|\^|~>?)[ \t]*)?#{PARTIAL}/
    RANGE = /\A[ \t]*(?:#{PARTIAL}[ \t]+-[ \t]+#{PARTIAL}|#{COMPARATOR}(?:[ \t]+#{COMPARATOR})*)[ \t]*\z/
    INTEGRITY = %r{\Asha384-[A-Za-z0-9+/]{64}\z}

    def initialize(app, fetch: method(:fetch))
      @app = app
      @path = File.join(app, PATH)
      @fetch = fetch
    end

    def pin(package, requested, path)
      path = path.delete_prefix('./') if path.is_a?(String)
      validate_request(package, requested, path)
      edit { |pins| pins[package] = resolve(package, requested, path) }
    end

    def update(package)
      edit do |pins|
        pin = existing_pin(pins, package)
        pins[package] = resolve(package, pin.fetch('requested'), pin.fetch('path'))
      end
    end

    def unpin(package)
      edit do |pins|
        existing_pin(pins, package)
        pins.delete(package)
      end
    end

    def import_map_html
      pins = read
      return '' if pins.empty?

      imports = pins.transform_values { |pin| pin.fetch('url') }
      integrity = pins.values.to_h { |pin| [pin.fetch('url'), pin.fetch('integrity')] }
      # Script contents are raw text in HTML. Keep '<' from starting an end tag.
      json = JSON.generate('imports' => imports, 'integrity' => integrity).gsub('<') { '\u003c' }
      "<script type=\"importmap\">#{json}</script>"
    end

    private

    def read
      document = JSON.parse(File.read(@path))
      pins = document['pins'] if document.is_a?(Hash)
      raise ArgumentError, 'Expected a pins object' unless pins.is_a?(Hash)

      pins.each do |package, pin|
        raise ArgumentError, "Invalid pin for #{package.inspect}" unless pin.is_a?(Hash)

        requested, path, version, url, integrity = pin.values_at('requested', 'path', 'version', 'url', 'integrity')
        validate_request(package, requested, path)
        validate_version(requested, version)
        unless url == module_url(package, version, path) && INTEGRITY.match?(integrity.to_s)
          raise ArgumentError, "Invalid URL or integrity for #{package.inspect}"
        end
      end
      pins
    rescue Errno::ENOENT
      {}
    rescue ArgumentError, JSON::ParserError => e
      raise ArgumentError, "#{PATH}: #{e.message}"
    end

    def edit
      File.open(@app) do |lock|
        raise "Could not lock app directory #{@app}" unless lock.flock(File::LOCK_EX)

        pins = read
        result = yield pins
        directory = File.dirname(@path)
        FileUtils.mkdir_p(directory)
        Tempfile.create('javascript-', directory) do |file|
          file.write("#{JSON.pretty_generate('pins' => pins.sort.to_h)}\n")
          file.close
          File.rename(file.path, @path)
        end
        result
      end
    end

    def existing_pin(pins, package)
      validate_package(package)
      pins.fetch(package) { raise ArgumentError, "No JavaScript pin for #{package.inspect}" }
    end

    def resolve(package, requested, path)
      name = URI.encode_www_form_component(package)
      query = URI.encode_www_form('specifier' => requested)
      url = "https://data.jsdelivr.com/v1/packages/npm/#{name}/resolved?#{query}"
      metadata = JSON.parse(@fetch.call(url))
      version = metadata['version'] if metadata.is_a?(Hash)
      validate_version(requested, version)
      url = module_url(package, version, path)
      source = @fetch.call(url)

      { 'requested' => requested, 'path' => path, 'version' => version, 'url' => url,
        'integrity' => "sha384-#{Digest::SHA384.base64digest(source)}" }
    rescue JSON::ParserError => e
      raise "Invalid jsDelivr resolution for #{package.inspect}: #{e.message}"
    end

    def module_url(package, version, path)
      "#{CDN}#{package}@#{version}/#{path}"
    end

    def validate_request(package, requested, path)
      validate_package(package)
      unless valid_specifier?(requested)
        raise ArgumentError, "Expected an exact npm version or range, got #{requested.inspect}"
      end
      unless path.is_a?(String) && path.end_with?('.js', '.mjs') &&
             path.split('/', -1).all? { |segment| PATH_SEGMENT.match?(segment) && !%w[. ..].include?(segment) }
        raise ArgumentError, "Expected a package-relative .js or .mjs path, got #{path.inspect}"
      end
    end

    def valid_specifier?(requested)
      return false unless requested.is_a?(String) && requested.bytesize <= 512

      ranges = requested.split('||', -1)
      !ranges.empty? && ranges.all? { |range| RANGE.match?(range) }
    end

    def validate_package(package)
      return if package.is_a?(String) && package.bytesize <= 214 && PACKAGE.match?(package)

      raise ArgumentError, "Invalid npm package name #{package.inspect}"
    end

    def validate_version(requested, version)
      return if version.is_a?(String) && VERSION.match?(version) && (!VERSION.match?(requested) || requested == version)

      raise ArgumentError, "Invalid resolved version #{version.inspect} for #{requested.inspect}"
    end

    def fetch(url)
      require 'net/http'
      require 'openssl'

      uri = URI(url)
      options = { use_ssl: true, open_timeout: 10, read_timeout: 15 }
      # A relocatable Ruby may outlive OpenSSL's compiled-in certificate path.
      if ENV.values_at('SSL_CERT_FILE', 'SSL_CERT_DIR').all?(&:nil?) && !File.file?(OpenSSL::X509::DEFAULT_CERT_FILE)
        ca_file = %w[/etc/ssl/cert.pem /etc/ssl/certs/ca-certificates.crt].find { |path| File.file?(path) }
        options[:ca_file] = ca_file if ca_file
      end
      response = Net::HTTP.start(uri.host, uri.port, **options) do |http|
        http.get(uri.request_uri)
      end
      raise "Could not fetch #{url} (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)
      if url.start_with?(CDN) && !%w[application/javascript text/javascript application/ecmascript
                                     text/ecmascript].include?(response.content_type)
        raise "Expected JavaScript at #{url}, got #{response.content_type.inspect}"
      end

      response.body
    end
  end
end
