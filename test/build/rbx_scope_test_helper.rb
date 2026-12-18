# frozen_string_literal: true

require "minitest/autorun"
require "cgi"
require "json"
require "tmpdir"
require_relative "../../framework/rbx"
require_relative "../../framework/html"

module RBXScopeTestHelper
  private

  def compile(source, client: nil)
    RBX.new(source, "fixture.rbx").compile(client: client).server_source
  end

  def evaluate(compiled)
    namespace = Module.new
    namespace.module_eval(compiled, "fixture.rbx", 1)
    namespace
  end

  def render(source)
    evaluate(compile(source)).view
  end
end
