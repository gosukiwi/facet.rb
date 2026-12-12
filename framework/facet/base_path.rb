# frozen_string_literal: true

require_relative 'environment'

module Facet
  # Validates the public mount prefix and removes it for route matching.
  module BasePath
    def self.parse(value)
      valid = value == '/' || (value.match?(%r{\A/[A-Za-z0-9_~.-]+(?:/[A-Za-z0-9_~.-]+)*\z}) &&
        value.split('/').drop(1).none? { |segment| ['.', '..'].include?(segment) })
      raise ArgumentError, 'FACET_BASE_PATH must be / or slash-separated unreserved path segments' unless valid

      value
    end

    def self.configure(value = Environment.new.fetch('FACET_BASE_PATH', '/'))
      @current = parse(value).dup.freeze
    end

    def self.current
      @current || +'/'
    end

    def self.prefix(path)
      base = current
      return path if base == '/'
      return base.dup if path == '/'

      "#{base}#{path}"
    end

    def self.strip(path)
      base = current
      return path if base == '/'
      return +'/' if path == base
      return path[base.length..] if path.start_with?("#{base}/")

      nil
    end
  end
end
