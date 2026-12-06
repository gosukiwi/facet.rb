require "minitest/autorun"
require "open3"
require "tmpdir"

class QualityCLITest < Minitest::Test
  CLI = File.expand_path("../bin/facet", __dir__)

  def test_lint_is_read_only_and_format_corrects_only_layout
    Dir.mktmpdir do |app|
      File.write(File.join(app, ".rubocop.yml"), <<~YAML)
        AllCops:
          NewCops: disable
          DisabledByDefault: true
        Layout/TrailingWhitespace:
          Enabled: true
        Lint/DuplicateHashKey:
          Enabled: true
      YAML
      file = File.join(app, "example.rb")
      source = "{ a: 1, a: 2 }  \n"
      File.write(file, source)
      output, status = run_facet(app, "lint", "example.rb", env: { "RUBOCOP_OPTS" => "--autocorrect-all" })
      refute status.success?, output
      assert_equal source, File.read(file)
      output, status = run_facet(app, "format", "example.rb")
      assert status.success?, output
      assert_equal "{ a: 1, a: 2 }\n", File.read(file)
      output, status = run_facet(app, "lint", "example.rb")
      refute status.success?, output
      assert_includes output, "Lint/DuplicateHashKey"
    end
  end

  def test_rejects_option_arguments
    Dir.mktmpdir do |app|
      output, status = run_facet(app, "lint", "--autocorrect-all")
      refute status.success?
      assert_includes output, "Paths must not start with -"
    end
  end

  private

  def run_facet(app, *args, env: {})
    Open3.capture2e(env, CLI, *args, chdir: app)
  end
end
