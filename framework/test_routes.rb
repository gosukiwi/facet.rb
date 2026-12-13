# frozen_string_literal: true

require_relative 'test_assertions'

module Facet
  # Loads route tests that issue HTTP requests against a running app.
  class TestRoutes
    def initialize(default_server, server)
      @default_server = default_server
      @server = server
    end

    def run(files)
      FacetTest.reset
      files.each { |file| load_route_test(file) }
      FacetTest.success?
    end

    private

    def load_route_test(file)
      default_server = @default_server
      server = @server
      context = Module.new do
        define_method(:browser_session) { default_server.browser_session }
        define_method(:with_test_server) { |env: {}, &block| server.with_test_server(env: env, &block) }
      end
      load(file, context)
    end
  end
end
