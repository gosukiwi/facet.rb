# frozen_string_literal: true

require 'fileutils'
require 'open3'

module Facet
  # Creates starter apps and prepares their local runtime and Git hooks.
  class Starter
    NAME = /\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/
    NAME_RULE = 'Use lowercase letters and digits, starting with a letter; separate segments with single hyphens.'
    ROOT = File.expand_path('starter', __dir__)
    RUNTIME = File.realpath(__dir__)

    def initialize(directory, input: $stdin, output: $stdout)
      @directory, @input, @output = directory, input, output
    end

    def create(name = nil)
      name = ask_name if name.nil?
      raise NAME_RULE unless NAME.match?(name)

      database = ask_database
      destination = File.join(@directory, name)
      begin
        Dir.mkdir(destination)
      rescue Errno::EEXIST
        raise "Destination already exists: #{name}"
      end
      begin
        copy_templates(destination, name, database)
        self.class.new(destination, input: @input, output: @output).start
      rescue StandardError
        FileUtils.remove_entry(destination) if File.directory?(destination) && !File.symlink?(destination)
        raise
      end
      @output.puts "Created #{name}"
    end

    def start
      raise 'Run facet start from a starter app root.' unless File.file?(File.join(@directory, '.facet-starter')) &&
                                                              File.file?(File.join(@directory, 'spin.toml'))

      runtime = File.join(@directory, '.facet', 'runtime')
      if File.exist?(runtime) || File.symlink?(runtime)
        raise "Conflicting runtime path: #{runtime}" unless File.symlink?(runtime) && File.realpath(runtime) == RUNTIME
      end
      git_dir = File.join(@directory, '.git')
      unless File.exist?(git_dir) || File.symlink?(git_dir)
        run_git('init', '--quiet')
      end
      root, status = Open3.capture2('git', 'rev-parse', '--show-toplevel', chdir: @directory, err: File::NULL)
      raise 'App root must be its own Git repository.' unless status.success? && File.realpath(root.strip) == File.realpath(@directory)

      hooks, status = Open3.capture2('git', 'config', '--local', '--get', 'core.hooksPath', chdir: @directory)
      if status.success? && hooks.strip != '.githooks'
        raise "Conflicting core.hooksPath: #{hooks.strip}"
      end
      run_git('config', '--local', 'core.hooksPath', '.githooks') unless status.success?
      FileUtils.mkdir_p(File.dirname(runtime))
      File.symlink(RUNTIME, runtime) unless File.symlink?(runtime)
      @output.puts 'Facet runtime and Git hooks are ready.'
    end

    private

    def ask_name
      loop do
        @output.print 'App name: '
        name = read_line
        return name if NAME.match?(name)

        @output.puts NAME_RULE
      end
    end

    def ask_database
      loop do
        @output.print 'Database (SQLite/PostgreSQL) [SQLite]: '
        value = read_line.downcase
        return 'sqlite' if value.empty? || value == 'sqlite'
        return 'postgresql' if value == 'postgresql'

        @output.puts 'Choose SQLite or PostgreSQL.'
      end
    end

    def read_line
      line = @input.gets
      raise 'Cancelled: input ended.' unless line

      line.strip
    end

    def copy_templates(destination, name, database)
      version = File.read(File.join(RUNTIME, 'spin.toml'))[/^version\s*=\s*"([^"]+)"/, 1]
      [File.join(ROOT, 'common'), File.join(ROOT, database)].each do |source|
        Dir.glob('**/*', File::FNM_DOTMATCH, base: source).sort.each do |relative|
          next if %w[. ..].include?(File.basename(relative))

          from = File.join(source, relative)
          target = File.join(destination, relative.sub(/\.template\z/, ''))
          if File.directory?(from)
            FileUtils.mkdir_p(target)
          elsif relative.end_with?('.template')
            contents = File.binread(from).gsub('{{APP_NAME}}', name).gsub('{{FACET_VERSION}}', version)
            File.binwrite(target, contents)
            File.chmod(File.stat(from).mode & 0o777, target)
          else
            FileUtils.cp(from, target, preserve: true)
          end
        end
      end
    end

    def run_git(*args)
      raise "Git failed: #{args.join(' ')}" unless system('git', *args, chdir: @directory)
    end
  end
end
