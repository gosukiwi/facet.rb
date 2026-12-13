require "minitest/autorun"
require "net/http"
require "tmpdir"
require "json"
require_relative "../framework/test_server"

class MemoryCacheAppTest < Minitest::Test
  def test_compiled_app_reuses_expires_and_invalidates_cached_values
    skip "Set SPINEL_DIR for the compiled cache test" unless ENV["SPINEL_DIR"]

    app = File.expand_path("fixtures/memory_cache", __dir__)
    Dir.mktmpdir("facet-memory-cache") do |workspace|
      Facet::TestServer.new(app, workspace).run do |server|
        origin = server.origin
        long_uri = URI("#{origin}/value/long")
        short_uri = URI("#{origin}/value/short")
        read = ->(uri) { JSON.parse(Net::HTTP.get(uri)) }
        assert_equal 1, read.call(long_uri)
        assert_equal 1, read.call(long_uri)

        assert_equal 1, read.call(short_uri)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        value = 1
        while value == 1 && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          sleep 0.05
          value = read.call(short_uri)
        end
        assert_equal 2, value, "cached value did not expire within five seconds"

        request = Net::HTTP::Delete.new(long_uri)
        request["Origin"] = origin
        response = Net::HTTP.start(long_uri.host, long_uri.port) { |http| http.request(request) }
        assert_equal "200", response.code
        assert_equal true, JSON.parse(response.body)
        assert_equal 2, read.call(long_uri)
      end
    end
  end
end
