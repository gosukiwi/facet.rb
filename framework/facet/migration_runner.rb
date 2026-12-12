# frozen_string_literal: true

module Facet
  # Shared migration command parsing, target selection, and status formatting.
  module MigrationRunner
    STEP_PATTERN = /\A[1-9]\d*\z/
    SIMPLE_COMMANDS = {
      [] => [:up, nil],
      ['up'] => [:up, nil],
      ['down'] => [:down, 1],
      ['redo'] => [:redo, 1],
      ['status'] => [:status, nil]
    }.freeze
    private_constant :SIMPLE_COMMANDS

    def self.parse_command(args)
      return SIMPLE_COMMANDS[args] if SIMPLE_COMMANDS.key?(args)
      return [args[0].to_sym, parse_steps(args[1])] if args.length == 2 && %w[down redo].include?(args[0])

      raise 'Invalid migrate command; expected: facet migrate [up | down [steps] | redo [steps] | status]'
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
      applied_set = applied_versions.to_h { |version| [version.to_s, true] }
      sorted = migrations.sort_by { |entry| entry_version(entry).to_i }
      known_set = sorted.to_h { |entry| [entry_version(entry), true] }

      sorted.map { |entry| status_line(entry, applied_set) } + missing_status_lines(applied_set, known_set)
    end

    def self.status_line(entry, applied_set)
      version = entry_version(entry)
      state = applied_set.key?(version) ? 'applied' : 'pending'
      suffix = entry_down(entry) ? '' : ' (no down)'
      "#{version}\t#{entry_name(entry)}\t#{state}#{suffix}"
    end
    private_class_method :status_line

    def self.missing_status_lines(applied_set, known_set)
      applied_set.keys.reject { |version| known_set.key?(version) }.sort_by(&:to_i).map do |version|
        "#{version}\t(missing)\tapplied"
      end
    end
    private_class_method :missing_status_lines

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
