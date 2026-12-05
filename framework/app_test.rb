require "pathname"
require "tmpdir"

module Facet
  class AppTest
    TEST_DIRECTORIES = %w[operations routes components].freeze

    def initialize(app)
      @app = File.realpath(app)
    end

    def run(path = nil)
      suites = test_files(path)
      raise "No app tests found in #{File.join(@app, 'test')}" if suites.empty?

      Dir.mktmpdir("facet-test-") do |workspace|
        workspace = File.realpath(workspace)
        suites.map { |suite, files| send("run_#{suite}", files, workspace) }.all?
      end
    end

    private

    def test_files(path)
      suites = TEST_DIRECTORIES.to_h do |name|
        directory = File.join(@app, "test", name)
        files = Dir.glob("**/*_test.rb", base: directory).map { |file| File.join(directory, file) }
        [name, files.select { |file| File.file?(file) }]
      end
      mounts, renders = suites.delete("components").partition { |file| file.end_with?("_mount_test.rb") }
      suites["render"] = renders
      suites["mount"] = mounts
      return suites.reject { |_, files| files.empty? } unless path

      selected = File.expand_path(path, @app)
      suite = suites.find { |_, files| files.include?(selected) }&.first
      raise "No app test at #{path}. Pass a *_test.rb file under #{TEST_DIRECTORIES.map { |name| "test/#{name}/" }.join(' or ')}." unless suite

      {suite => [selected]}
    end

    def run_operations(files, workspace)
      require_relative "build"
      build = Build.new(@app)
      entry = File.join(workspace, "operation.rb")
      executable = File.join(workspace, "operation")

      files.map do |file|
        imports = [File.join(__dir__, "test_assertions.rb"), file].map do |source|
          relative = Pathname.new(source).relative_path_from(Pathname.new(workspace)).to_s
          "require_relative #{relative.dump}"
        end
        File.write(entry, (imports + ["exit 1 unless FacetTest.success?"]).join("\n") + "\n")
        build.compile_operation_test(entry, executable)
        system({"FACET_ENV" => "test", "FACET_DATABASE" => nil}, [executable, executable], chdir: @app)
      end.all?
    end

    def run_render(files, workspace)
      run_components(files, File.join(workspace, "render"))
    end

    def run_mount(files, workspace)
      run_components(files, File.join(workspace, "mount"), browser: true)
    end

    def run_components(files, directory, browser: false)
      require_relative "test_components"

      FileUtils.mkdir_p(directory)
      TestComponents.new(@app, directory, browser: browser).run(files)
    end

    def run_routes(files, workspace)
      require_relative "test_server"
      require_relative "test_routes"

      TestServer.new(@app, workspace).run do |origin|
        TestRoutes.new(origin).run(files)
      end
    end
  end
end
