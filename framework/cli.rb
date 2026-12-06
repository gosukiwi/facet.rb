# frozen_string_literal: true

module Facet
  # Dispatches commands issued through the Facet executable.
  module CLI
    USAGE = <<~USAGE
      Usage: facet new [app-name] | facet start
             facet migrate [database] | facet build | facet dev [port] | facet test [path] | facet runtime-path
             facet lint [paths...] | facet format [--check] [paths...]
             facet schema install NAME (sessions | rate-limits | jobs | cache)
             facet js pin PACKAGE VERSION --path PATH
             facet js update PACKAGE
             facet js unpin PACKAGE
    USAGE

    COMMANDS = {
      'new' => [:new_app, 0..1], 'start' => [:start, 0..0],
      'migrate' => [:migrate, 0..1], 'build' => [:build, 0..0], 'test' => [:test, 0..1], 'dev' => [:dev, 0..1],
      'runtime-path' => [:runtime_path, 0..0], '--help' => [:help, 0..0], '-h' => [:help, 0..0],
      'schema' => [:install_schema, 2..2], 'js' => [:javascript, 2..4],
      'lint' => [:lint, 0..], 'format' => [:format, 0..]
    }.freeze
    private_constant :COMMANDS

    def self.run(argv)
      command, *args = argv
      handler, arity = COMMANDS.fetch(command) { abort USAGE }
      abort USAGE unless arity.cover?(args.size)

      send(handler, *args)
    rescue LoadError => e
      raise unless e.path == 'pg'

      abort "Missing Ruby database driver: #{e.path}"
    rescue StandardError => e
      abort e.message
    end

    def self.new_app(name = nil)
      require_relative 'starter'
      Starter.new(Dir.pwd).create(name)
    end

    def self.start
      require_relative 'starter'
      Starter.new(Dir.pwd).start
    end

    def self.migrate(*args)
      require_relative 'migrate'
      Migrate.run(Dir.pwd, args)
    end

    def self.build
      require_relative 'build'
      Build.new(Dir.pwd).run
    end

    def self.test(path = nil)
      require_relative 'app_test'
      exit 1 unless AppTest.new(Dir.pwd).run(path)
    end

    def self.dev(port = 3000)
      require_relative 'dev'
      dev = Dev.new(Dir.pwd, port)
      %w[INT TERM].each { |signal| Signal.trap(signal) { dev.shutdown } }
      dev.run
    end

    def self.runtime_path
      puts __dir__
    end

    def self.help
      puts USAGE
    end

    def self.install_schema(action, name)
      abort USAGE unless action == 'install'

      schemas = { 'sessions' => :sessions, 'rate-limits' => :rate_limits, 'jobs' => :jobs, 'cache' => :cache }
      schema = schemas.fetch(name) do
        abort "Unknown schema #{name.inspect}; choose sessions, rate-limits, jobs, or cache"
      end
      require_relative 'schema_install'
      SchemaInstall.new(Dir.pwd, schema).run
    end

    def self.javascript(*args)
      case args
      in ['pin', package, requested, '--path', path]
        puts "Pinned #{package} at #{javascript_pins.pin(package, requested, path).fetch('version')}"
      in ['update', package] then puts "Updated #{package} to #{javascript_pins.update(package).fetch('version')}"
      in ['unpin', package]
        javascript_pins.unpin(package)
        puts "Unpinned #{package}"
      else
        abort USAGE
      end
    end

    def self.javascript_pins
      require_relative 'javascript_pins'
      JavaScriptPins.new(Dir.pwd)
    end

    def self.lint(*paths)
      quality(paths, layout: false, correct: false)
    end

    def self.format(*paths)
      check = paths.first == '--check'
      paths.shift if check
      quality(paths, layout: true, correct: !check)
    end

    def self.quality(paths, layout:, correct:)
      if File.exist?('.rubocop') && !File.directory?('.rubocop')
        abort 'Remove .rubocop; configure rules in .rubocop.yml. Facet lint and format use fixed modes.'
      end
      abort 'Paths must not start with -; use ./ for such paths' if paths.any? { |path| path.start_with?('-') }

      ENV.delete('RUBOCOP_OPTS')
      require 'rubocop'
      options = ['--force-exclusion']
      options.concat(['--only', 'Layout']) if layout
      options << '--autocorrect' if correct
      exit RuboCop::CLI.new.run([*options, '--', *paths])
    end
    private_class_method :new_app, :start, :migrate, :build, :test, :dev, :runtime_path, :help, :install_schema,
                         :javascript, :javascript_pins, :lint, :format, :quality
  end
end

Facet::CLI.run(ARGV)
