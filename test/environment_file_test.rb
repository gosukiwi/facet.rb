require "minitest/autorun"
require "tmpdir"
require "open3"
require "rbconfig"
require "json"
require "fileutils"
require_relative "../framework/facet/environment"

class EnvironmentFileTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)

  def test_file_values_are_literals_and_process_values_win
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, ".env"), <<~ENVFILE)
        # comment
        export FACET_SAMPLE_A=first
        FACET_SAMPLE_A=last # comment
        FACET_SAMPLE_B='literal $HOME # text'
        FACET_SAMPLE_C="double \\n literal"
        FACET_SAMPLE_EMPTY=
        FACET_SAMPLE_D=first
        FACET_SAMPLE_D=last
      ENVFILE
      env = {"FACET_ENV_FILE" => ".env", "FACET_SAMPLE_A" => "", "FACET_SAMPLE_B" => nil,
             "FACET_SAMPLE_C" => nil, "FACET_SAMPLE_EMPTY" => nil, "FACET_SAMPLE_D" => nil}
      output, status = run_loader(directory, env)
      assert status.success?, output
      assert_equal ["", "literal $HOME # text", 'double \\n literal', "", "last"], JSON.parse(output)
    end
  end

  def test_invalid_file_is_atomic_and_reports_line_without_value
    Dir.mktmpdir do |directory|
      env = {"FACET_ENV_FILE" => ".env", "FACET_SAMPLE_A" => nil}
      script = <<~RUBY
        require "facet/environment"
        begin
          Facet::Environment.load_file
        rescue => error
          puts error.message
          puts ENV["FACET_SAMPLE_A"].inspect
        end
      RUBY
      ["BROKEN=secret value", "BROKEN=secret\0value", "BROKEN=secret\xFF".b, "BROKEN=secret\vvalue", "BROKEN=secret\rvalue"].each do |invalid|
        File.binwrite(File.join(directory, ".env"), "FACET_SAMPLE_A=valid\n#{invalid}\n")
        output, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, "-e", script, chdir: directory)
        assert status.success?, output
        assert_includes output, ".env:2"
        refute_includes output, "secret"
        assert output.end_with?("nil\n")
      end
    end
  end

  def test_absent_selection_does_not_read_a_file_and_missing_selection_fails
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, ".env"), "FACET_SAMPLE_A=sentinel\n")
      output, status = run_loader(directory, {"FACET_ENV_FILE" => nil, "FACET_SAMPLE_A" => nil})
      assert status.success?, output
      assert_nil JSON.parse(output).first
      output, status = run_loader(directory, {"FACET_ENV_FILE" => "missing.env"})
      refute status.success?
      assert_includes output, "missing.env"
    end
  end

  def test_host_migrate_passes_loaded_values_without_file_selector
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, ".env"), "FACET_SAMPLE_A=loaded\n")
      FileUtils.mkdir_p(File.join(directory, "build"))
      child = File.join(directory, "build", "server")
      File.write(child, "#!/usr/bin/env ruby\nputs [ENV['FACET_SAMPLE_A'], ENV['FACET_ENV_FILE'].inspect].join(':')\n")
      File.chmod(0o755, child)
      env = {"FACET_ENV_FILE" => ".env", "FACET_SAMPLE_A" => nil, "FACET_DATABASE" => nil}
      command = File.expand_path("../bin/facet", __dir__)
      output, status = Open3.capture2e(env, command, "migrate", chdir: directory)
      assert status.success?, output
      assert_equal "loaded:nil\n", output
    end
  end

  def test_host_migrate_passes_selected_database_to_older_servers
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, ".env"), "FACET_DATABASE=selected.sqlite\n")
      FileUtils.mkdir_p(File.join(directory, "build"))
      child = File.join(directory, "build", "server")
      File.write(child, "#!/usr/bin/env ruby\nputs [ENV['FACET_DATABASE'], ARGV].inspect\n")
      File.chmod(0o755, child)
      env = {"FACET_ENV_FILE" => ".env", "FACET_DATABASE" => nil}
      command = File.expand_path("../bin/facet", __dir__)
      output, status = Open3.capture2e(env, command, "migrate", "down", "1", chdir: directory)
      assert status.success?, output
      assert_equal %Q{["selected.sqlite", ["migrate", "down", "1"]]\n}, output
      output, status = Open3.capture2e(env, command, "migrate", chdir: directory)
      assert status.success?, output
      assert_equal %Q{["selected.sqlite", ["migrate"]]\n}, output
    end
  end

  def test_host_migrate_selects_postgresql_from_file
    Dir.mktmpdir do |directory|
      Dir.mkdir(File.join(directory, "migrations"))
      File.write(File.join(directory, "migrations", "001_create.up.sql"), "SELECT 1;")
      File.write(File.join(directory, ".env"), "FACET_DATABASE=postgresql://db.example/test\n")
      script = <<~RUBY
        require "migrate"
        require "postgres_migrate"
        module Facet::PostgresMigrate
          def self.run(url, _migrations, command: :up, steps: nil, out: $stdout, env: nil); puts url; end
        end
        Facet::Migrate.run(Dir.pwd, [])
      RUBY
      env = {"FACET_ENV_FILE" => ".env", "FACET_DATABASE" => nil}
      output, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, "-e", script, chdir: directory)
      assert status.success?, output
      assert_equal "postgresql://db.example/test\n", output
    end
  end

  def test_database_and_postgres_predicate
    assert_nil Facet::Environment.new({}).database
    assert_nil Facet::Environment.new({"FACET_DATABASE" => nil}).database
    assert_equal "", Facet::Environment.new({"FACET_DATABASE" => ""}).database
    assert_equal "db/app.sqlite3", Facet::Environment.new({"FACET_DATABASE" => "db/app.sqlite3"}).database
    assert_equal "postgres://localhost/app", Facet::Environment.new({"FACET_DATABASE" => "postgres://localhost/app"}).database

    refute Facet::Environment.new({}).postgres?
    refute Facet::Environment.new({"FACET_DATABASE" => nil}).postgres?
    refute Facet::Environment.new({"FACET_DATABASE" => ""}).postgres?
    refute Facet::Environment.new({"FACET_DATABASE" => "db/app.sqlite3"}).postgres?
    assert Facet::Environment.new({"FACET_DATABASE" => "postgres://localhost/app"}).postgres?
    assert Facet::Environment.new({"FACET_DATABASE" => "postgresql://localhost/app"}).postgres?
  end

  def test_instance_methods_delegate_to_source
    source = {"FOO" => "bar", "BAZ" => nil}
    env = Facet::Environment.new(source)

    assert_equal "bar", env["FOO"]
    assert_nil env["MISSING"]

    assert_equal "bar", env.fetch("FOO")
    assert_equal "default", env.fetch("MISSING", "default")
    assert_equal "from_block:MISSING", env.fetch("MISSING") { |k| "from_block:#{k}" }
    assert_raises(KeyError) { env.fetch("MISSING") }

    assert_equal true, env.key?("FOO")
    assert_equal true, env.key?("BAZ")
    assert_equal false, env.key?("MISSING")

    assert_equal ["bar", nil, nil], env.values_at("FOO", "BAZ", "MISSING")
    assert_equal %w[FOO BAZ], env.keys
    assert_equal source, env.to_h

    assert_equal "bar", env.delete("FOO")
    assert_nil env.delete("MISSING")
    assert_equal false, env.key?("FOO")
  end

  def test_class_does_not_expose_global_env_proxies
    %i[[] fetch key? delete values_at keys to_h database postgres?].each do |method_name|
      refute_respond_to Facet::Environment, method_name
    end
  end

  private

  def run_loader(directory, env)
    script = 'require "facet/environment"; Facet::Environment.load_file; puts JSON.generate(%w[FACET_SAMPLE_A FACET_SAMPLE_B FACET_SAMPLE_C FACET_SAMPLE_EMPTY FACET_SAMPLE_D].map { |key| ENV[key] })'
    Open3.capture2e(env, RbConfig.ruby, "-rjson", "-I", FRAMEWORK, "-e", script, chdir: directory)
  end
end
