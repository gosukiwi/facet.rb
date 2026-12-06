require "minitest/autorun"
require_relative "../framework/facet"
require_relative "../framework/facet/jobs"

class ApplicationTest < Minitest::Test
  def test_jobs_require_database
    error = assert_raises(ArgumentError) { Facet::Application.new(jobs: {}, operations: ->(_services) {}) }
    assert_match(/database/, error.message)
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
