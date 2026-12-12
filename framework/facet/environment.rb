# frozen_string_literal: true

module Facet
  # Reads process settings and loads an explicitly selected environment file.
  class Environment
    MISSING = Object.new.freeze
    private_constant :MISSING

    def initialize(source = ENV)
      @source = source
    end

    def [](key)
      @source[key]
    end

    def fetch(key, default = MISSING, &fallback)
      return @source.fetch(key, &fallback) if default.equal?(MISSING)

      @source.fetch(key, default, &fallback)
    end

    def key?(key)
      @source.key?(key)
    end

    def delete(key)
      @source.delete(key)
    end

    def values_at(*keys)
      @source.values_at(*keys)
    end

    def self.[](key)
      ENV[key]
    end

    def self.fetch(key, default = MISSING, &fallback)
      return ENV.fetch(key, &fallback) if default.equal?(MISSING)

      ENV.fetch(key, default, &fallback)
    end

    def self.key?(key)
      ENV.key?(key)
    end

    def self.delete(key)
      ENV.delete(key)
    end

    def self.values_at(*keys)
      ENV.values_at(*keys)
    end

    def self.keys
      ENV.keys
    end

    def self.to_h
      ENV.to_h
    end

    def self.database(source = ENV)
      source['FACET_DATABASE']
    end

    def self.postgres?(source = ENV)
      database(source)&.start_with?('postgresql://', 'postgres://') == true
    end

    def self.load_file(target = ENV)
      path = target['FACET_ENV_FILE']
      return unless path

      entries = read_entries(path)
      entries.each { |key, value| target[key] = value if target[key].nil? }
    end

    def self.read_entries(path)
      entries = {}
      File.read(path).lines.each_with_index do |line, index|
        line = line.chomp
        next if line.strip.empty? || line.lstrip.start_with?('#')

        key, value = parse_assignment(line)
        entries[key] = value
      rescue ArgumentError, EncodingError
        raise ArgumentError, "Invalid environment file #{path}:#{index + 1}"
      end
      entries
    end
    private_class_method :read_entries

    def self.parse_assignment(line)
      raise ArgumentError if line.include?("\0")

      match = /\A[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*
               (?:'([^']*)'|"([^"]*)"|([^\s#'"]*))(?:[ \t]+\#.*|[ \t]*)\z/x.match(line)
      raise ArgumentError unless match

      [match[1], match[2] || match[3] || match[4]]
    end
    private_class_method :parse_assignment
  end
end
