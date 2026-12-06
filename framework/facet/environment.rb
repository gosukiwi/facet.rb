module Facet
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

    def self.load_file(target = ENV)
      path = target["FACET_ENV_FILE"]
      return unless path

      entries = {}
      File.read(path).lines.each_with_index do |line, index|
        begin
          line = line.chomp
          next if line.strip.empty? || line.lstrip.start_with?("#")

          raise ArgumentError if line.include?("\0")
          match = /\A[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(?:'([^']*)'|"([^"]*)"|([^\s#'"]*))(?:[ \t]+#.*|[ \t]*)\z/.match(line)
          raise ArgumentError unless match
          entries[match[1]] = match[2] || match[3] || match[4]
        rescue ArgumentError, EncodingError
          raise ArgumentError, "Invalid environment file #{path}:#{index + 1}"
        end
      end
      entries.each { |key, value| target[key] = value if target[key].nil? }
    end
  end
end
