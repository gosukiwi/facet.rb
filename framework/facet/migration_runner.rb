# frozen_string_literal: true

module Facet
  # Shared migration command parsing, target selection, and status formatting.
  module MigrationRunner
    SCHEMA_MIGRATIONS_SQL = 'CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)'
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

    def self.run(entries, command:, steps:, out:, engine:)
      case command
      when :up then apply_up(entries, engine)
      when :down then with_batch_transaction(engine) { revert_down(entries, engine, steps) }
      when :redo then with_batch_transaction(engine) { redo_steps(entries, engine, steps) }
      when :status then print_status(entries, engine, out)
      else raise ArgumentError, "Unknown migrate command: #{command.inspect}"
      end
    end

    def self.select_down_targets(applied_versions, migrations_by_version, steps)
      versions = applied_versions.map(&:to_s).sort_by { |version| -version.to_i }.first(steps)
      return [] if versions.empty?

      versions.map do |version|
        entry = migrations_by_version[version]
        raise "Applied migration version #{version} is missing from migrations" unless entry
        raise "#{entry[:name]}: has no down migration" if entry[:down].nil?

        entry
      end
    end

    def self.format_status(migrations, applied_versions)
      applied_set = applied_versions.to_h { |version| [version.to_s, true] }
      sorted = migrations.sort_by { |entry| entry[:version].to_i }
      known_set = sorted.to_h { |entry| [entry[:version].to_s, true] }

      sorted.map { |entry| status_line(entry, applied_set) } + missing_status_lines(applied_set, known_set)
    end

    def self.with_batch_transaction(engine, &block)
      return engine.in_batch_transaction(&block) if engine.respond_to?(:in_batch_transaction)

      yield
    end
    private_class_method :with_batch_transaction

    def self.apply_up(entries, engine)
      entries.sort_by { |entry| entry[:version].to_i }.each { |entry| engine.apply_entry(entry) }
    end
    private_class_method :apply_up

    def self.revert_down(entries, engine, steps)
      down_targets(entries, engine, steps).each { |entry| engine.revert_entry(entry) }
    end
    private_class_method :revert_down

    def self.redo_steps(entries, engine, steps)
      targets = down_targets(entries, engine, steps)
      targets.each { |entry| engine.revert_entry(entry) }
      targets.reverse_each { |entry| engine.apply_entry(entry) }
    end
    private_class_method :redo_steps

    def self.print_status(entries, engine, out)
      format_status(entries, engine.applied_versions).each { |line| out.puts(line) }
    end
    private_class_method :print_status

    def self.down_targets(entries, engine, steps)
      by_version = entries.each_with_object({}) { |entry, map| map[entry[:version].to_s] = entry }
      select_down_targets(engine.applied_versions, by_version, steps || 1)
    end
    private_class_method :down_targets

    def self.status_line(entry, applied_set)
      version = entry[:version].to_s
      state = applied_set.key?(version) ? 'applied' : 'pending'
      suffix = entry[:down] ? '' : ' (no down)'
      "#{version}\t#{entry[:name]}\t#{state}#{suffix}"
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
  end
end
