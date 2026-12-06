# frozen_string_literal: true

require 'pathname'
require 'tmpdir'

module Facet
  # Runs an app’s native operations, HTTP route, and browser component tests.
  class AppTest
    TEST_DIRECTORIES = %w[operations routes components].freeze

    def initialize(app)
      @app = File.realpath(app)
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
      suites = TEST_DIRECTORIES.to_h do |name|
        directory = File.join(@app, 'test', name)
        files = Dir.glob('**/*_test.rb', base: directory).map { |file| File.join(directory, file) }
        [name, files.select { |file| File.file?(file) }]
      end
      return suites.reject { |_, files| files.empty? } unless path

      selected = File.expand_path(path, @app)
      suite = suites.find { |_, files| files.include?(selected) }&.first
      unless suite
        raise "No app test at #{path}. Pass a *_test.rb file under #{TEST_DIRECTORIES.map do |name|
          "test/#{name}/"
        end.join(' or ')}."
      end

      { suite => [selected] }
    end

    def run_operations(files, workspace)
      require_relative 'build'
      build = Build.new(@app)
      entry = File.join(workspace, 'operation.rb')
      executable = File.join(workspace, 'operation')
      mailers = BuildViews.new(@app, workspace, mail_only: true).compile_mailers
      mail_imports = mailers.map { |path| "require_relative #{path.dump}" }
      mail_imports.unshift('require "facet"') unless mail_imports.empty?

      files.map do |file|
        imports = [File.join(__dir__, 'test_assertions.rb'), file].map do |source|
          relative = Pathname.new(source).relative_path_from(Pathname.new(workspace)).to_s
          "require_relative #{relative.dump}"
        end
        File.write(entry, "#{(mail_imports + imports + ['exit 1 unless FacetTest.success?']).join("\n")}\n")
        build.compile_operation_test(entry, executable)
        system({ 'FACET_ENV' => 'test', 'FACET_DATABASE' => nil }, [executable, executable], chdir: @app)
      end.all?
    end

    def run_components(files, workspace)
      require_relative 'test_components'

      TestComponents.new(@app, workspace).run(files)
    end

    def run_routes(files, workspace)
      require_relative 'test_server'
      require_relative 'test_routes'

      TestServer.new(@app, workspace).run do |origin|
        TestRoutes.new(origin).run(files)
      end
    end
  end
end
