# frozen_string_literal: true

require 'pathname'
require 'tmpdir'
require_relative 'facet/environment'

module Facet
  # Runs an app’s native operations, HTTP route, and browser component tests.
  class AppTest
    TEST_DIRECTORIES = %w[operations routes components].freeze

    def initialize(app, env: Environment.new)
      @app = File.realpath(app)
      @env = env
    end

    def run(path = nil)
      suites = test_files(path)
      raise "No app tests found in #{File.join(@app, 'test')}" if suites.empty?

      Dir.mktmpdir('facet-test-') do |workspace|
        workspace = File.realpath(workspace)
        suites.map { |suite, files| send("run_#{suite}", files, workspace) }.all?
      end
    end

    private

    def test_files(path)
      suites = TEST_DIRECTORIES.to_h { |name| [name, files_in_suite(name)] }
      return suites.reject { |_, files| files.empty? } unless path

      select_test_file(path, suites)
    end

    def files_in_suite(name)
      directory = File.join(@app, 'test', name)
      files = Dir.glob('**/*_test.rb', base: directory).map { |file| File.join(directory, file) }
      files.select { |file| File.file?(file) }
    end

    def select_test_file(path, suites)
      selected = File.expand_path(path, @app)
      suite = suites.find { |_, files| files.include?(selected) }&.first
      return { suite => [selected] } if suite

      directories = TEST_DIRECTORIES.map { |name| "test/#{name}/" }.join(' or ')
      raise "No app test at #{path}. Pass a *_test.rb file under #{directories}."
    end

    def run_operations(files, workspace)
      require_relative 'build'
      build = Build.new(@app, @env)
      mail = mail_imports(workspace)
      files.map { |file| run_operation(build, file, workspace, mail) }.all?
    end

    def mail_imports(workspace)
      mailers = BuildViews.new(@app, workspace, mail_only: true).compile_mailers
      imports = mailers.map { |path| "require_relative #{path.dump}" }
      imports.unshift('require "facet"') unless imports.empty?
      imports
    end

    def run_operation(build, file, workspace, mail_imports)
      entry = File.join(workspace, 'operation.rb')
      executable = File.join(workspace, 'operation')
      imports = operation_imports(file, workspace)
      File.write(entry, "#{(mail_imports + imports + ['exit 1 unless FacetTest.success?']).join("\n")}\n")
      build.compile_operation_test(entry, executable)
      system(@env.to_h.merge('FACET_ENV' => 'test', 'FACET_DATABASE' => nil), [executable, executable], chdir: @app)
    end

    def operation_imports(file, workspace)
      [File.join(__dir__, 'test_assertions.rb'), file].map do |source|
        relative = Pathname.new(source).relative_path_from(Pathname.new(workspace)).to_s
        "require_relative #{relative.dump}"
      end
    end

    def run_components(files, workspace)
      require_relative 'test_components'

      TestComponents.new(@app, workspace, env: @env).run(files)
    end

    def run_routes(files, workspace)
      require_relative 'test_server'
      require_relative 'test_routes'

      server = TestServer.new(@app, workspace, env: @env)
      server.run do |origin|
        TestRoutes.new(origin, server).run(files)
      end
    end
  end
end
