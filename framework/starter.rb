# frozen_string_literal: true

require 'fileutils'
require_relative 'build_toolchain'
require_relative 'starter_setup'

module Facet
  # Creates starter apps and prepares their local runtime and Git hooks.
  class Starter
    NAME = /\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/
    NAME_RULE = 'Use lowercase letters and digits, starting with a letter; separate segments with single hyphens.'
    ROOT = File.expand_path('starter', __dir__)

    def initialize(directory, input: $stdin, output: $stdout)
      @directory = directory
      @input = input
      @output = output
    end

    def create(name = nil)
      name = ask_name if name.nil?
      raise NAME_RULE unless NAME.match?(name)

      database = ask_database
      destination = File.join(@directory, name)
      claim(destination, name)
      generate(destination, name, database)
      @output.puts "Created #{name}"
    end

    private

    def claim(destination, name)
      Dir.mkdir(destination)
    rescue Errno::EEXIST
      raise "Destination already exists: #{name}"
    end

    def generate(destination, name, database)
      copy_templates(destination, name, database)
      StarterSetup.new(destination, @output).run(fresh: true)
    rescue StandardError
      FileUtils.remove_entry(destination) if File.directory?(destination) && !File.symlink?(destination)
      raise
    end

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
      version = File.read(File.join(StarterSetup::RUNTIME, 'spin.toml'))[/^version\s*=\s*"([^"]+)"/, 1]
      [File.join(ROOT, 'common'), File.join(ROOT, database)].each do |source|
        Dir.glob('**/*', File::FNM_DOTMATCH, base: source).sort.each do |relative|
          next if %w[. ..].include?(File.basename(relative))

          copy_entry(source, relative, destination, name, version)
        end
      end
    end

    def copy_template(from, target, name, version)
      values = { 'APP_NAME' => name, 'FACET_VERSION' => version, 'SPINEL_RELEASE' => BuildToolchain::SPINEL_RELEASE,
                 'SPINEL_SOURCE_SHA256' => BuildToolchain::SPINEL_SOURCE_SHA256 }
      contents = File.binread(from).gsub(/\{\{(APP_NAME|FACET_VERSION|SPINEL_RELEASE|SPINEL_SOURCE_SHA256)\}\}/) do
        values.fetch(Regexp.last_match(1))
      end
      File.binwrite(target, contents)
      File.chmod(File.stat(from).mode & 0o777, target)
    end

    def copy_entry(source, relative, destination, name, version)
      from = File.join(source, relative)
      target = File.join(destination, relative.sub(/\.template\z/, ''))
      if File.directory?(from)
        FileUtils.mkdir_p(target)
      elsif relative.end_with?('.template')
        copy_template(from, target, name, version)
      else
        FileUtils.cp(from, target, preserve: true)
      end
    end
  end
end
