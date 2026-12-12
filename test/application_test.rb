require "minitest/autorun"
require "tmpdir"
$LOAD_PATH.unshift(File.expand_path("../framework", __dir__))
require_relative "../framework/facet"
require_relative "../framework/facet/jobs"

class ApplicationTest < Minitest::Test
  def test_default_database_and_services
    previous = ENV["FACET_DATABASE"]
    ENV["FACET_DATABASE"] = ":memory:"
    app = Facet::Application.new(jobs: {}, cache: :memory, mailer: -> { :mailer }, operations: ->(services) { services })
    first = app.handler_slot("build", []).operations
    second = app.operations("build", [])
    assert_instance_of SQLite3::Database, first.database
    refute_same first.database, second.database
    assert_instance_of Facet::Jobs::Queue, first.jobs
    assert_same first.cache, second.cache
    assert_equal :mailer, first.mailer
  ensure
    first&.database&.close
    second&.database&.close
    ENV["FACET_DATABASE"] = previous
  end

  def test_default_database_handles_unset_and_empty_values
    previous = ENV["FACET_DATABASE"]
    ENV.delete("FACET_DATABASE")
    app = Facet::Application.new(operations: ->(services) { services })
    assert_nil app.operations("build", []).database
    jobs_app = Facet::Application.new(jobs: {}, operations: ->(services) { services })
    assert_equal "SQL jobs require a database connection", assert_raises(RuntimeError) { jobs_app.operations("build", []) }.message
    ENV["FACET_DATABASE"] = ""
    assert_equal "FACET_DATABASE must name a database", assert_raises(RuntimeError) { app.operations("build", []) }.message
  ensure
    ENV["FACET_DATABASE"] = previous
  end

  def test_app_mail_configuration_for_http_and_workers
    keys = %w[FACET_MAIL_FROM FACET_MAIL_PREVIEW_DIR]
    previous = ENV.to_h.slice(*keys)
    keys.each { |key| ENV.delete(key) }
    app = Facet::Application.new(database: ->(*) {}, operations: ->(services) { services })
    assert_nil app.operations("build", []).mailer

    Dir.mktmpdir do |directory|
      app = Facet::Application.new(database: ->(*) {}, operations: ->(services) { services },
        mail: {mode: :preview, from: "posts@example.org", preview_dir: directory})
      http = app.handler_slot("build", []).operations
      worker = app.operations("build", [])
      [http, worker].each do |services|
        services.mailer.deliver(to: "reader@example.org", subject: "Welcome", text: "Hello")
      end
      assert_equal 2, Dir.glob("*.eml", base: directory).size
    end
  ensure
    keys.each { |key| ENV[key] = previous[key] }
  end

  def test_default_database_uses_app_synchronous_default_and_deployment_override
    previous_database = ENV["FACET_DATABASE"]
    previous_sync = ENV["FACET_SQLITE_SYNCHRONOUS"]
    ENV["FACET_DATABASE"] = ":memory:"
    ENV.delete("FACET_SQLITE_SYNCHRONOUS")
    app = Facet::Application.new(sqlite_synchronous: "invalid", operations: ->(services) { services })
    assert_match(/synchronous/, assert_raises(ArgumentError) { app.operations("build", []) }.message)
    ENV["FACET_SQLITE_SYNCHRONOUS"] = "NORMAL"
    connection = app.migration_database("build", [])
    assert_instance_of SQLite3::Database, connection
  ensure
    connection&.close
    ENV["FACET_DATABASE"] = previous_database
    ENV["FACET_SQLITE_SYNCHRONOUS"] = previous_sync
  end

  def test_sql_handler_services_use_the_slot_connection
    connection = SQLite3::Database.new(":memory:")
    app = Facet::Application.new(database: ->(*) { connection }, operations: ->(services) { services },
      session: 60, rate_limit_store: :sql)
    slot = app.handler_slot("build", [])
    connection.execute_batch(File.read(File.expand_path("../framework/facet/session/schema/sqlite.up.sql", __dir__)))
    connection.execute_batch(File.read(File.expand_path("../framework/facet/rate_limit/schema/sqlite.up.sql", __dir__)))
    assert_equal 60, slot.session_config.lifetime_seconds
    slot.session_config.store.replace(nil, "token", {"user" => 3}, Time.now.to_i + 60)
    assert_equal({"user" => 3}, slot.session_config.store.load("token")["data"])
    assert_nil slot.rate_limit_store.consume("test", "key", 1, 60)
    assert_operator slot.rate_limit_store.consume("test", "key", 1, 60), :>, 0
    assert_same connection, app.operations("build", []).database
  ensure
    connection&.close
  end

  def test_sql_cache_requires_supported_connection
    app = Facet::Application.new(database: ->(*) { nil }, cache: :sql, operations: ->(services) { services })
    assert_match(/database/i, assert_raises(RuntimeError) { app.operations("build", []) }.message)
    app = Facet::Application.new(database: ->(*) { Object.new }, cache: :sql, operations: ->(services) { services })
    assert_match(/unsupported/i, assert_raises(RuntimeError) { app.operations("build", []) }.message)
  end

  def test_sql_cache_uses_connection_and_custom_configuration
    previous = ENV["FACET_DATABASE"]
    ENV["FACET_DATABASE"] = ":memory:"
    app = Facet::Application.new(cache: :sql, operations: ->(services) { services })
    services = app.handler_slot("build", []).operations
    services.database.execute_batch(File.read(File.expand_path("../framework/facet/cache/schema/sqlite.up.sql", __dir__)))
    assert services.cache.write("key", {"value" => 1}, expires_in: 60)
    assert_equal({"value" => 1}, services.cache.read("key"))
    assert_equal 1, services.database.get_first_value("SELECT count(*) FROM facet_cache_entries")
    services.database.execute("BEGIN")
    services.cache.write("rolled-back", 2, expires_in: 60)
    services.database.execute("ROLLBACK")
    assert_nil services.cache.read("rolled-back")
    assert_nil services.jobs
    services.database.close
    custom = Object.new
    app = Facet::Application.new(database: ->(build, args) { [build, args] }, cache: custom,
      operations: ->(value) { value })
    services = app.operations("build", ["argument"])
    assert_equal ["build", ["argument"]], services.database
    assert_same custom, services.cache
  ensure
    services&.database&.close if services&.database.respond_to?(:close)
    ENV["FACET_DATABASE"] = previous
  end

  def test_custom_migration_factory_preserves_empty_arguments
    previous = ENV["FACET_DATABASE"]
    ENV["FACET_DATABASE"] = "selected.sqlite"
    app = Facet::Application.new(database: ->(_build, args) { args }, operations: ->(_) {})
    assert_equal [], app.migration_database("build", [])
    assert_equal ["selected.sqlite", "extra"], app.migration_database("build", ["ignored.sqlite", "extra"])
  ensure
    ENV["FACET_DATABASE"] = previous
  end

  def test_migration_database_accepts_postgresql_url_with_custom_factory
    previous = ENV["FACET_DATABASE"]
    ["postgresql://user:pass@localhost/app_test", "postgres://user:pass@localhost/app_test"].each do |url|
      ENV["FACET_DATABASE"] = url
      app = Facet::Application.new(database: ->(build, args) { [build, args] }, operations: ->(_) {})
      assert_equal ["build", [url, "extra"]], app.migration_database("build", ["ignored.sqlite", "extra"])
      assert_equal ["build", []], app.migration_database("build", [])
    end
  ensure
    ENV["FACET_DATABASE"] = previous
  end

  def test_migration_database_returns_nil_without_environment_database
    previous = ENV["FACET_DATABASE"]
    ENV["FACET_DATABASE"] = ":memory:"
    app = Facet::Application.new(operations: ->(services) { services })
    db = app.migration_database("build", ["status"])
    assert_instance_of SQLite3::Database, db
    assert_equal "", db.execute("PRAGMA database_list").first[2]
    db.close
    db = nil
    ENV.delete("FACET_DATABASE")
    assert_nil app.migration_database("build", ["status"])
  ensure
    db&.close rescue nil
    ENV["FACET_DATABASE"] = previous
  end

  def test_jobs_reject_a_missing_connection_before_building_operations
    app = Facet::Application.new(database: ->(_build, _args) { nil }, jobs: {},
      operations: ->(_services) { flunk "operations must not start" })
    error = assert_raises(RuntimeError) { app.operations("build", []) }
    assert_equal "SQL jobs require a database connection", error.message
  end

  def test_operations_receive_connection_and_queue
    connection = Object.new
    app = Facet::Application.new(database: ->(build, args) { [build, args]; connection },
      jobs: {"deliver" => ->(_operations, _args) {}}, operations: ->(services) { services },
      session: ->(_services) { flunk "operations-only startup must not configure sessions" })
    services = app.operations("build", ["arg"])
    assert_same connection, services.database
    assert_instance_of Facet::Jobs::Queue, services.jobs
  end
  def test_handler_slot_shares_services_between_operations_and_session
    seen = []
    app = Facet::Application.new(database: ->(_build, _args) { Object.new },
      operations: ->(services) { seen << services; "operations" },
      session: ->(services) { seen << services; "session" })
    slot = app.handler_slot("build", [])
    assert_same seen.fetch(0), seen.fetch(1)
    assert_equal "operations", slot.operations
    assert_equal "session", slot.session_config
  end
end
