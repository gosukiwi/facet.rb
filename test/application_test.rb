require "minitest/autorun"
require_relative "../framework/facet"
require_relative "../framework/facet/jobs"

class ApplicationTest < Minitest::Test
  def test_jobs_require_database
    error = assert_raises(ArgumentError) { Facet::Application.new(jobs: {}, operations: ->(_services) {}) }
    assert_match(/database/, error.message)
  end

  def test_operations_receive_connection_queue_and_role
    connection = Object.new
    app = Facet::Application.new(database: ->(build, args) { [build, args]; connection },
      jobs: {"deliver" => ->(_operations, _args) {}}, operations: ->(services) { services })
    services = app.operations("build", ["arg"], role: :worker)
    assert_same connection, services.database
    assert_instance_of Facet::Jobs::Queue, services.jobs
    assert_equal :worker, services.role
  end
end
