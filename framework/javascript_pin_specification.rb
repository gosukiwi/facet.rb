# frozen_string_literal: true

module Facet
  # Validates package names, npm version specifications, and module paths before pinning.
  module JavaScriptPinSpecification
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

    private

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
  end
  private_constant :JavaScriptPinSpecification
end
