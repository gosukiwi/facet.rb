module Facet
  module MigrationRunner
    STEP_PATTERN = /\A[1-9]\d*\z/

    def self.parse_command(args)
      case args
      when [], ["up"]
        [:up, nil]
      when ["down"]
        [:down, 1]
      when ["redo"]
        [:redo, 1]
      when ["status"]
        [:status, nil]
      else
        if args.length == 2 && (args[0] == "down" || args[0] == "redo")
          return [args[0].to_sym, parse_steps(args[1])]
        end

        raise "Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]"
      end
    end

    def self.select_down_targets(applied_versions, migrations_by_version, steps)
      versions = applied_versions.map(&:to_s).sort_by { |version| -version.to_i }.first(steps)
      return [] if versions.empty?

      versions.map do |version|
        entry = migrations_by_version[version]
        raise "Applied migration version #{version} is missing from migrations" unless entry
        raise "#{entry_name(entry)}: has no down migration" if entry_down(entry).nil?

        entry
      end
    end

    def self.format_status(migrations, applied_versions)
      applied_set = applied_versions.each_with_object({}) { |version, set| set[version.to_s] = true }
      known_set = {}
      lines = []

      migrations.sort_by { |entry| entry_version(entry).to_i }.each do |entry|
        version = entry_version(entry)
        known_set[version] = true
        state = applied_set.key?(version) ? "applied" : "pending"
        suffix = entry_down(entry) ? "" : " (no down)"
        lines << "#{version}\t#{entry_name(entry)}\t#{state}#{suffix}"
      end

      applied_set.keys.reject { |version| known_set.key?(version) }.sort_by(&:to_i).each do |version|
        lines << "#{version}\t(missing)\tapplied"
      end

      lines
    end

    def self.parse_steps(raw_steps)
      raise "Invalid step count #{raw_steps}; expected a positive integer" unless STEP_PATTERN.match?(raw_steps)

      raw_steps.to_i
    end
    private_class_method :parse_steps

    def self.entry_version(entry)
      (entry.is_a?(Hash) ? entry[:version] : entry[0]).to_s
    end
    private_class_method :entry_version

    def self.entry_name(entry)
      entry.is_a?(Hash) ? entry[:name] : entry[1]
    end
    private_class_method :entry_name

    def self.entry_down(entry)
      if entry.is_a?(Hash)
        entry.key?(:down_path) ? entry[:down_path] : entry[:down_sql]
      else
        entry[3]
      end
    end
    private_class_method :entry_down
  end
end
