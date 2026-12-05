module Facet
  module CLI
    USAGE = "Usage: facet migrate [database] | facet build | facet dev [port] | facet test [path] | facet runtime-path"

    def self.run(argv)
      case argv
      in ["migrate", *args] if args.size <= 1
        require_relative "migrate"
        Migrate.new(Dir.pwd, args.first || ENV["FACET_DATABASE"]).run
      in ["build"]
        require_relative "build"
        Build.new(Dir.pwd).run
      in ["test", *args] if args.size <= 1
        require_relative "app_test"
        exit 1 unless AppTest.new(Dir.pwd).run(args.first)
      in ["dev", *args] if args.size <= 1
        require_relative "dev"
        dev = Dev.new(Dir.pwd, args.first || 3000)
        %w[INT TERM].each { |signal| Signal.trap(signal) { dev.shutdown } }
        dev.run
      in ["runtime-path"]
        puts __dir__
      in ["--help"] | ["-h"]
        puts USAGE
      else
        abort USAGE
      end
    rescue LoadError => error
      raise unless %w[pg sqlite3].include?(error.path)

      abort "Missing Ruby database driver: #{error.path}"
    rescue StandardError => error
      abort error.message
    end
  end
end

Facet::CLI.run(ARGV)
