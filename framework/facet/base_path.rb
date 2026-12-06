module Facet
  module BasePath
    def self.parse(value)
      valid = value == "/" || (value.match?(%r{\A/[A-Za-z0-9_~.\-]+(?:/[A-Za-z0-9_~.\-]+)*\z}) &&
        value.split("/").drop(1).none? { |segment| segment == "." || segment == ".." })
      raise ArgumentError, "FACET_BASE_PATH must be / or slash-separated unreserved path segments" unless valid

      value
    end

    def self.configure(value = ENV.fetch("FACET_BASE_PATH", "/"))
      @current = parse(value).dup.freeze
    end

    def self.current
      @current || "/"
    end

    def self.strip(path)
      base = current
      return path if base == "/"
      return "/" if path == base
      return path[base.length..-1] if path.start_with?(base + "/")

      nil
    end
  end
end
