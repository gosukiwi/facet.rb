# frozen_string_literal: true

module Facet
  # Dispatches commands issued through the Facet executable.
  module CLI
    USAGE = <<~USAGE
      Usage: facet migrate [database] | facet build | facet dev [port] | facet test [path] | facet runtime-path
             facet lint [paths...] | facet format [--check] [paths...]
             facet jobs install | facet cache install
             facet js pin PACKAGE VERSION --path PATH
             facet js update PACKAGE
             facet js unpin PACKAGE
    USAGE

    def self.run(argv)
      case argv
      in ['migrate', *args] if args.size <= 1
        require_relative 'migrate'
        Migrate.run(Dir.pwd, args)
      in [command, *paths] if %w[lint format].include?(command)
        check = command == 'format' && paths.first == '--check'
        quality(paths.drop(check ? 1 : 0), layout: command == 'format', correct: command == 'format' && !check)
      in ['build']
        require_relative 'build'
        Build.new(Dir.pwd).run
      in ['test', *args] if args.size <= 1
        require_relative 'app_test'
        exit 1 unless AppTest.new(Dir.pwd).run(args.first)
      in ['dev', *args] if args.size <= 1
        require_relative 'dev'
        dev = Dev.new(Dir.pwd, args.first || 3000)
        %w[INT TERM].each { |signal| Signal.trap(signal) { dev.shutdown } }
        dev.run
      in ['jobs', 'install']
        require_relative 'schema_install'
        SchemaInstall.new(Dir.pwd, :jobs).run
      in ['cache', 'install']
        require_relative 'schema_install'
        SchemaInstall.new(Dir.pwd, :cache).run
      in ['runtime-path']
        puts __dir__
      in ['js', 'pin', package, requested, '--path', path]
        require_relative 'javascript_pins'
        pin = JavaScriptPins.new(Dir.pwd).pin(package, requested, path)
        puts "Pinned #{package} at #{pin.fetch('version')}"
      in ['js', 'update', package]
        require_relative 'javascript_pins'
        pin = JavaScriptPins.new(Dir.pwd).update(package)
        puts "Updated #{package} to #{pin.fetch('version')}"
      in ['js', 'unpin', package]
        require_relative 'javascript_pins'
        JavaScriptPins.new(Dir.pwd).unpin(package)
        puts "Unpinned #{package}"
      in ['--help'] | ['-h']
        puts USAGE
      else
        abort USAGE
      end
    rescue LoadError => e
      raise unless e.path == 'pg'

      abort "Missing Ruby database driver: #{e.path}"
    rescue StandardError => e
      abort e.message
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
    private_class_method :quality

  end
end

Facet::CLI.run(ARGV)
