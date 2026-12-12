# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'tempfile'
require 'uri'
require_relative 'facet/environment'
require_relative 'javascript_pin_specification'
require_relative 'javascript_pin_fetch'

module Facet
  # Manages the pinned browser modules in an app’s import map.
  class JavaScriptPins
    include JavaScriptPinSpecification

    PATH = 'config/javascript.json'
    INTEGRITY = %r{\Asha384-[A-Za-z0-9+/]{64}\z}

    def initialize(app, fetch: nil, env: Environment.new)
      @app = app
      @path = File.join(app, PATH)
      @fetch = fetch || ->(url) { JavaScriptPinFetch.get(url, env: env) }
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

      pins.each { |package, pin| validate_pin(package, pin) }
      pins
    rescue Errno::ENOENT
      {}
    rescue ArgumentError, JSON::ParserError => e
      raise ArgumentError, "#{PATH}: #{e.message}"
    end

    def validate_pin(package, pin)
      raise ArgumentError, "Invalid pin for #{package.inspect}" unless pin.is_a?(Hash)

      requested, path, version, url, integrity = pin.values_at('requested', 'path', 'version', 'url', 'integrity')
      validate_request(package, requested, path)
      validate_version(requested, version)
      return if url == module_url(package, version, path) && INTEGRITY.match?(integrity.to_s)

      raise ArgumentError, "Invalid URL or integrity for #{package.inspect}"
    end

    def edit
      File.open(@app) do |lock|
        raise "Could not lock app directory #{@app}" unless lock.flock(File::LOCK_EX)

        pins = read
        result = yield pins
        persist(pins)
        result
      end
    end

    def persist(pins)
      directory = File.dirname(@path)
      FileUtils.mkdir_p(directory)
      Tempfile.create('javascript-', directory) do |file|
        file.write("#{JSON.pretty_generate('pins' => pins.sort.to_h)}\n")
        file.close
        File.rename(file.path, @path)
      end
    end

    def existing_pin(pins, package)
      validate_package(package)
      pins.fetch(package) { raise ArgumentError, "No JavaScript pin for #{package.inspect}" }
    end

    def resolve(package, requested, path)
      version = resolve_version(package, requested)
      validate_version(requested, version)
      url = module_url(package, version, path)
      source = @fetch.call(url)

      { 'requested' => requested, 'path' => path, 'version' => version, 'url' => url,
        'integrity' => "sha384-#{Digest::SHA384.base64digest(source)}" }
    rescue JSON::ParserError => e
      raise "Invalid jsDelivr resolution for #{package.inspect}: #{e.message}"
    end

    def resolve_version(package, requested)
      name = URI.encode_www_form_component(package)
      query = URI.encode_www_form('specifier' => requested)
      url = "https://data.jsdelivr.com/v1/packages/npm/#{name}/resolved?#{query}"
      metadata = JSON.parse(@fetch.call(url))
      metadata['version'] if metadata.is_a?(Hash)
    end

    def module_url(package, version, path)
      "#{JavaScriptPinFetch::CDN}#{package}@#{version}/#{path}"
    end
  end
end
