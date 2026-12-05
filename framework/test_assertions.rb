module FacetTest
  def self.run(name)
    yield
    puts "PASS #{name}"
  rescue StandardError => error
    @failed = true
    warn "FAIL #{name}: #{error.message}"
  end

  def self.success?
    !@failed
  end

  def self.reset
    @failed = false
  end
end

def test(name)
  FacetTest.run(name) { yield }
end

def assert_equal(expected, actual)
  return if expected == actual

  raise "assert_equal expected #{expected.inspect}, received #{actual.inspect}"
end

def assert_includes(collection, value)
  return if collection.include?(value)

  raise "assert_includes expected #{collection.inspect} to include #{value.inspect}"
end
