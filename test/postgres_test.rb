require "minitest/autorun"
require "open3"
require "openssl"
require "timeout"
require "uri"
require "tmpdir"
require_relative "../framework/build"

class PostgresTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)
  FIXTURE = File.expand_path("fixtures/postgres_connection.rb", __dir__)

  def test_mri_startup_error_hides_driver_details
    require_relative "../framework/facet/postgres"
    original = PG.method(:connect)
    PG.define_singleton_method(:connect) { |**| raise PG::ConnectionBad, "test-secret" }

    begin
      raise "Earlier test-secret error"
    rescue RuntimeError
      error = assert_raises(RuntimeError) { Facet::Postgres.open("postgres://user:test-secret@localhost/db") }
    end
    assert_equal "Cannot open the configured PostgreSQL database", error.message
    assert_nil error.cause
  ensure
    PG.define_singleton_method(:connect, original) if original
  end

  def test_mri_open_rejects_inherited_services_without_exposing_credentials
    require_relative "../framework/facet/postgres"
    old_service = ENV["PGSERVICE"]
    ENV["PGSERVICE"] = "test-service-secret"
    original = PG.method(:connect)
    PG.define_singleton_method(:connect) { |**| flunk "Facet let libpq read the ambient service" }

    error = assert_raises(RuntimeError) { Facet::Postgres.open("postgres://user:test-url-secret@localhost/db") }
    assert_equal "Unset PGSERVICE to use a Facet PostgreSQL URL", error.message
    assert_nil error.cause
    assert_equal "test-service-secret", ENV["PGSERVICE"]
  ensure
    PG.define_singleton_method(:connect, original) if original
    ENV["PGSERVICE"] = old_service
  end

  def test_mri_open_preserves_libpq_environment_for_another_connection
    url = ENV["FACET_TEST_PG_TLS_URL"]
    skip "Set FACET_TEST_PG_TLS_URL for the PostgreSQL TLS test" unless url

    require_relative "../framework/facet/postgres"
    original = PG.method(:connect)
    old_name = ENV["PGAPPNAME"]
    wait_for_facet = Queue.new
    resume_facet = Queue.new
    ENV["PGAPPNAME"] = "facet-test-ambient"
    PG.define_singleton_method(:connect) do |*args, **options, &block|
      if options.key?(:host)
        wait_for_facet << true
        resume_facet.pop
      end
      original.call(*args, **options, &block)
    end

    facet = Thread.new do
      db = Facet::Postgres.open(url)
      begin
        db.execute("SHOW application_name").first.first
      ensure
        db.close
      end
    end
    Timeout.timeout(15) do
      wait_for_facet.pop
      PG.connect(url) do |db|
        assert_equal "facet-test-ambient", db.exec("SHOW application_name").getvalue(0, 0)
      end
      resume_facet << true
      refute_equal "facet-test-ambient", facet.value
    end
  ensure
    begin
      facet&.kill&.join
    ensure
      PG.define_singleton_method(:connect, original) if original
      ENV["PGAPPNAME"] = old_name if original
    end
  end

  def test_connection_on_mri
    skip "Set FACET_TEST_PG_TLS_URL for the PostgreSQL TLS test" unless ENV["FACET_TEST_PG_TLS_URL"]

    with_ca_file_formats do |env|
      env = env.merge("PGHOSTADDR" => "invalid-address", "PGSSLMODE" => "disable",
        "PGSSLROOTCERT" => File::NULL, "PGSSLNEGOTIATION" => "direct", "PGSSLCERTMODE" => "require",
        "PGOPTIONS" => "-c invalid_option=true", "PGPASSWORD" => "ambient")
      output, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, FIXTURE)
      assert status.success?, output
      assert_includes output, "PostgreSQL connection verified"
    end
  end

  def test_connection_on_spinel
    skip "Set FACET_TEST_PG_TLS_URL and SPINEL_DIR for the native PostgreSQL TLS test" unless ENV["FACET_TEST_PG_TLS_URL"] && ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-postgres") do |app|
      File.write(File.join(app, "spin.toml"), <<~TOML)
        [package]
        name = "facet-postgres-test"
        [dependencies]
        facet = { path = #{FRAMEWORK.dump} }
      TOML
      executable = File.join(app, "postgres-test")
      Facet::Build.new(app).compile_operation_test(FIXTURE, executable)
      with_ca_file_formats do |env|
        output, status = Open3.capture2e(env, executable)
        assert status.success?, output
        assert_includes output, "PostgreSQL connection verified"
      end
    end
  end

  def test_cli_migrate_uses_pem_and_ignores_inherited_service
    skip "Set FACET_TEST_PG_TLS_URL and SPINEL_DIR for the native PostgreSQL TLS test" unless ENV["FACET_TEST_PG_TLS_URL"] && ENV["SPINEL_DIR"]

    with_ca_file_formats do |env|
      skip "Set sslrootcert on FACET_TEST_PG_TLS_URL to test CA formats" if env.empty?

      Dir.mktmpdir("facet-pg-migrate") do |app|
        File.write(File.join(app, "spin.toml"), <<~TOML)
          [package]
          name = "facet-postgres-migrate-test"
          [dependencies]
          facet = { path = #{FRAMEWORK.dump} }
        TOML
        File.write(File.join(app, "application.rb"), <<~RUBY)
          Application = Facet::Application.new(operations: ->(_services) {})
        RUBY
        Dir.mkdir(File.join(app, "app"))
        File.write(File.join(app, "app/page.rbx"), <<~RBX)
          module Page
            def self.render(_request)
              <div>ok</div>
            end
          end
        RBX
        Dir.mkdir(File.join(app, "migrations"))
        # Force the migration transaction to roll back after startup.
        File.write(File.join(app, "migrations/99999999999999999_tls_probe.up.sql"), "SELECT 1 / 0;")
        Facet::Build.new(app).run

        command = [File.expand_path("../bin/facet", __dir__), "migrate"]
        cli_env = {
          "PGSERVICE" => "facet-missing-service",
          "PGSERVICEFILE" => File.join(app, "missing.conf"),
          "FACET_DATABASE" => env.fetch("FACET_TEST_PG_PEM_URL")
        }
        output, status = Open3.capture2e(cli_env, *command, chdir: app)
        refute status.success?, output
        assert_includes output, "PostgreSQL migration failed (22012)"

        ["FACET_TEST_PG_DER_URL", "FACET_TEST_PG_TRUSTED_PEM_URL"].each do |name|
          cli_env["FACET_DATABASE"] = env.fetch(name)
          output, status = Open3.capture2e(cli_env, *command, chdir: app)
          refute status.success?, output
          assert_includes output, "Cannot open the configured PostgreSQL database"
        end
      end
    end
  end

  def test_execute_batch_delegates_to_connection_exec_and_returns_nil
    require_relative "../framework/facet/postgres"
    executed = []
    connection = Object.new
    connection.define_singleton_method(:exec) do |sql|
      executed << sql
      :pg_result
    end

    db = Facet::Postgres.new(connection)
    assert_nil db.execute_batch("DO $$ BEGIN NULL; END $$;")
    assert_equal ["DO $$ BEGIN NULL; END $$;"], executed
  end

  private

  def with_ca_file_formats
    url = URI.parse(ENV.fetch("FACET_TEST_PG_TLS_URL"))
    query = URI.decode_www_form(url.query.to_s).to_h
    rootcert = query["sslrootcert"]
    return yield({}) unless rootcert

    root = File.binread(rootcert)
    wrong_ca_url = ENV["FACET_TEST_PG_WRONG_CA_URL"]
    wrong_root = URI.decode_www_form(URI.parse(wrong_ca_url).query.to_s).to_h["sslrootcert"] if wrong_ca_url
    first_cert = wrong_root ? File.binread(wrong_root) : root
    Dir.mktmpdir("facet-pg-ca") do |directory|
      pem = File.join(directory, "bundle.pem")
      File.write(pem, "# Test CA bundle\n#{first_cert}\n#{root}")
      der = File.join(directory, "root.der")
      File.binwrite(der, OpenSSL::X509::Certificate.new(root).to_der)
      trusted_pem, errors, status = Open3.capture3("openssl", "x509", "-in", rootcert,
        "-addtrust", "serverAuth", "-trustout")
      assert status.success?, errors
      trusted_bundle = File.join(directory, "trusted.pem")
      File.write(trusted_bundle, "#{first_cert}\n#{trusted_pem}")
      formats = { "PEM" => pem, "DER" => der, "TRUSTED_PEM" => trusted_bundle }
      yield(formats.to_h do |format, file|
        url.query = URI.encode_www_form(query.merge("sslrootcert" => file))
        ["FACET_TEST_PG_#{format}_URL", url.to_s]
      end)
    end
  end
end
