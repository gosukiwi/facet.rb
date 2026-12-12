# frozen_string_literal: true

require_relative 'facet/environment'

module Facet
  # Dispatches commands issued through the Facet executable.
  module CLI
    USAGE = <<~USAGE
      Usage: facet new [app-name] | facet start
             facet migrate [up | down [steps] | redo [steps] | status] | facet build | facet dev [port] | facet test [path] | facet runtime-path
             facet lint [paths...] | facet format [--check] [paths...]
             facet schema install NAME (sessions | rate-limits | jobs | cache)
             facet js pin PACKAGE VERSION --path PATH
             facet js update PACKAGE
             facet js unpin PACKAGE
    USAGE

    COMMANDS = {
      'new' => [:new_app, 0..1], 'start' => [:start, 0..0],
      'migrate' => [:migrate, 0..2], 'build' => [:build, 0..0], 'test' => [:test, 0..1], 'dev' => [:dev, 0..1],
      'runtime-path' => [:runtime_path, 0..0], '--help' => [:help, 0..0], '-h' => [:help, 0..0],
      'schema' => [:install_schema, 2..2], 'js' => [:javascript, 2..4],
      'lint' => [:lint, 0..], 'format' => [:format, 0..]
    }.freeze
    private_constant :COMMANDS

    def self.run(argv, env: Environment.new)
      command, *args = argv
      handler, arity = COMMANDS.fetch(command) { abort USAGE }
      abort USAGE unless arity.cover?(args.size)

      send(handler, *args, env: env)
    rescue LoadError => e
      raise unless e.path == 'pg'

      abort "Missing Ruby database driver: #{e.path}"
    rescue StandardError => e
      abort e.message
    end

    def self.new_app(name = nil, env: Environment.new) # rubocop:disable Lint/UnusedMethodArgument
      require_relative 'starter'
      Starter.new(Dir.pwd).create(name)
    end

    def self.start(env: Environment.new)
      require_relative 'starter_setup'
      StarterSetup.new(Dir.pwd, $stdout, env: env).run
    end

    def self.migrate(*args, env: Environment.new)
      require_relative 'migrate'
      Migrate.run(Dir.pwd, args, env: env)
    end

    def self.build(env: Environment.new)
      require_relative 'build'
      Build.new(Dir.pwd, env).run
    end

    def self.test(path = nil, env: Environment.new) # rubocop:disable Lint/UnusedMethodArgument
      require_relative 'app_test'
      exit 1 unless AppTest.new(Dir.pwd).run(path)
    end

    def self.dev(port = 3000, env: Environment.new)
      require_relative 'dev'
      dev = Dev.new(Dir.pwd, port, env: env)
      %w[INT TERM].each { |signal| Signal.trap(signal) { dev.shutdown } }
      dev.run
    end

    def self.runtime_path(env: Environment.new) # rubocop:disable Lint/UnusedMethodArgument
      puts __dir__
    end

    def self.help(env: Environment.new) # rubocop:disable Lint/UnusedMethodArgument
      puts USAGE
    end

    def self.install_schema(action, name, env: Environment.new)
      abort USAGE unless action == 'install'

      schemas = { 'sessions' => :sessions, 'rate-limits' => :rate_limits, 'jobs' => :jobs, 'cache' => :cache }
      schema = schemas.fetch(name) do
        abort "Unknown schema #{name.inspect}; choose sessions, rate-limits, jobs, or cache"
      end
      require_relative 'schema_install'
      SchemaInstall.new(Dir.pwd, schema, env: env).run
    end

    def self.javascript(*args, env: Environment.new)
      case args
      in ['pin', package, requested, '--path', path]
        puts "Pinned #{package} at #{javascript_pins(env: env).pin(package, requested, path).fetch('version')}"
      in ['update', package]
        puts "Updated #{package} to #{javascript_pins(env: env).update(package).fetch('version')}"
      in ['unpin', package]
        javascript_pins(env: env).unpin(package)
        puts "Unpinned #{package}"
      else abort USAGE
      end
    end

    def self.javascript_pins(env: Environment.new)
      require_relative 'javascript_pins'
      JavaScriptPins.new(Dir.pwd, env: env)
    end

    def self.lint(*paths, env: Environment.new)
      quality(paths, layout: false, correct: false, env: env)
    end

    def self.format(*paths, env: Environment.new)
      check = paths.first == '--check'
      paths.shift if check
      quality(paths, layout: true, correct: !check, env: env)
    end

    def self.quality(paths, layout:, correct:, env: Environment.new)
      require_relative 'cli_quality'
      CLIQuality.run(paths, layout: layout, correct: correct, env: env)
    end
    private_class_method :new_app, :start, :migrate, :build, :test, :dev, :runtime_path, :help, :install_schema,
                         :javascript, :javascript_pins, :lint, :format, :quality
  end
end

Facet::CLI.run(ARGV)
