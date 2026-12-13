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

      entry = File.join(workspace, 'operation.rb')
      executable = File.join(workspace, 'operation')
      require_relative 'operation_test_sources'
      sources = OperationTestSources.new(workspace, File.join(@app, 'test')).prepare(files)
      write_operation_entry(entry, sources, workspace)
      Build.new(@app, @env).compile_operation_test(entry, executable)
      files.map { |file| run_operation(executable, file) }.all?
    end

    def mail_imports(workspace)
      mailers = BuildViews.new(@app, workspace, mail_only: true).compile_mailers
      imports = mailers.map { |path| "require_relative #{path.dump}" }
      imports.unshift('require "facet"') unless imports.empty?
      imports
    end

    def write_operation_entry(entry, sources, workspace)
      imports = mail_imports(workspace)
      imports << operation_import(File.join(__dir__, 'test_assertions.rb'), workspace)
      imports << 'case ENV["FACET_OPERATION_TEST_FILE"]'
      sources.each do |file, source|
        imports << "when #{file.dump}"
        imports << "  #{operation_import(source, workspace)}"
      end
      imports << 'end' << 'exit 1 unless FacetTest.success?'
      File.write(entry, "#{imports.join("\n")}\n")
    end

    def run_operation(executable, file)
      environment = @env.to_h.merge('FACET_ENV' => 'test', 'FACET_DATABASE' => nil, 'FACET_OPERATION_TEST_FILE' => file)
      return true if system(environment, [executable, executable], chdir: @app)

      warn "Operation test file failed: #{Pathname.new(file).relative_path_from(Pathname.new(@app))}"
      false
    end

    def operation_import(source, workspace)
      relative = Pathname.new(source).relative_path_from(Pathname.new(workspace)).to_s
      "require_relative #{relative.dump}"
    end

    def run_components(files, workspace)
      require_relative 'test_components'

      TestComponents.new(@app, workspace, env: @env).run(files)
    end

    def run_routes(files, workspace)
      require_relative 'test_server'
      require_relative 'test_routes'

      server = TestServer.new(@app, workspace, env: @env)
      server.run do |default_server|
        TestRoutes.new(default_server, server).run(files)
      end
    end
  end
end
