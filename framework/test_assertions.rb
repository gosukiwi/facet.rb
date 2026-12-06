# frozen_string_literal: true

# Tracks pass and fail results for native operation tests.
module FacetTest
  def self.run(name)
    yield
    puts "PASS #{name}"
  rescue StandardError => e
    @failed = true
    warn "FAIL #{name}: #{e.message}"
  end

  def self.success?
    !@failed
  end

  def self.reset
    @failed = false
  end
end

def test(name, &block)
  FacetTest.run(name, &block)
end

def assert_equal(expected, actual)
  return if expected == actual

  raise "assert_equal expected #{expected.inspect}, received #{actual.inspect}"
end

def assert_includes(collection, value)
  return if collection.include?(value)

  raise "assert_includes expected #{collection.inspect} to include #{value.inspect}"
end
