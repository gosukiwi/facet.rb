require_relative "../support/route_fixture"

class RouteDeclarationsTest < Minitest::Test
  include RouteFixture

  def test_invalid_route_settings_fail_build_with_source
    ["some_method", "some_method.freeze", "{}.freeze(1)", "{}.freeze {}", "{}.freeze.freeze", "{unknown: \"x\"}", "{cache_control: 1}", "{cache_control: \" \"}",
     "{cache_control: \"bad\\nheader\"}", "{cache_control: \"a\", cache_control: \"b\"}",
     "{cache_control: \"a\"}\n  SETTINGS = {}", "{cache_control: \"#{1}\".upcase}"].each do |value|
      write("app/route.rb", "module RootRoute\n  SETTINGS = #{value}\nend\n")
      output, status = build
      refute status.success?, value
      assert_includes output, "app/route.rb", value
    end
  end

  def test_rejects_nonliteral_settings_assignment_forms
    ["::RootRoute::SETTINGS = {}", "::RootRoute::SETTINGS ||= {}", "OTHER, ::RootRoute::SETTINGS = 1, {}",
     "self::SETTINGS = {}", "RootRoute::SETTINGS = {}", "SETTINGS += {}",
     "SETTINGS ||= {}", "SETTINGS &&= {}", "self::SETTINGS += {}",
     "self::SETTINGS ||= {}", "self::SETTINGS &&= {}",
     "SETTINGS, OTHER = {}, 1", "OTHER, self::SETTINGS = 1, {}",
     "SETTINGS = {}\n  self::SETTINGS = {}"].each do |assignment|
      write("app/route.rb", "module RootRoute\n  #{assignment}\n  def self.get(_request); Response.text('ok'); end\nend\n")
      output, status = build
      refute status.success?, assignment
      assert_includes output, "app/route.rb", assignment
    end
  end

  def test_rejects_settings_writes_in_module_control_flow_and_reopened_module
    ["SETTINGS = {} if true", "SETTINGS = {}\n  if true\n    SETTINGS = {}\n  end",
     "if true\n    self::SETTINGS ||= {}\n  end"].each do |source|
      write("app/route.rb", "module RootRoute\n  #{source}\n  def self.get(_request); Response.text('ok'); end\nend\n")
      output, status = build
      refute status.success?, source
      assert_includes output, "app/route.rb", source
    end
  end

  def test_invalid_settings_string_encoding_reports_source
    write("app/route.rb", 'module RootRoute' + "\n" + '  SETTINGS = {cache_control: "\\xFF"}' + "\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, "app/route.rb: invalid SETTINGS declaration"
  end

  def test_rejects_settings_writes_outside_first_route_module
    ["::RootRoute::SETTINGS = {cache_control: 'no-store'}",
     "module RootRoute\n  SETTINGS = {cache_control: 'no-store'}\nend",
     "module ::RootRoute\n  SETTINGS = {cache_control: 'no-store'}\nend",
     "module Other\n  module ::RootRoute\n    SETTINGS = {cache_control: 'no-store'}\n  end\nend",
     "begin\n  module RootRoute\n    SETTINGS = {cache_control: 'no-store'}\n  end\nend"].each do |later|
      write("app/route.rb", "module RootRoute\n  SETTINGS = {cache_control: 'public'}\n  def self.get(_request); Response.text('ok'); end\nend\n#{later}\n")
      output, status = build
      refute status.success?, later
      assert_includes output, "app/route.rb", later
    end
  end

  def test_route_settings_reads_are_not_writes
    write("app/route.rb", <<~RUBY)
      module RootRoute
        SETTINGS = {cache_control: "public"}
        def self.get(_request); Response.text("ok"); end
      end
      first, second = ::RootRoute::SETTINGS
    RUBY
    build!
  end

  def test_rejects_settings_writes_nested_in_other_assignments
    ["first, second = (::RootRoute::SETTINGS = {})",
     "Other::CONSTANT = (::RootRoute::SETTINGS = {})"].each do |assignment|
      write("app/route.rb", "module RootRoute\n  SETTINGS = {cache_control: 'public'}\n  def self.get(_request); Response.text('ok'); end\nend\n#{assignment}\n")
      output, status = build
      refute status.success?, assignment
      assert_includes output, "app/route.rb", assignment
    end
  end

  def test_route_settings_in_implicit_rescue_reports_source
    write("app/route.rb", <<~RUBY)
      module RootRoute
        SETTINGS = {cache_control: "no-store"}
      rescue StandardError
        nil
      end
    RUBY
    output, status = build
    refute status.success?
    assert_includes output, "app/route.rb: invalid SETTINGS declaration"
  end

  def test_unrelated_module_with_rescue_builds
    write("app/route.rb", <<~RUBY)
      module RootRoute
        def self.get(_request); Response.text("ok"); end
      end
      module Helper
        VALUE = 1
      rescue StandardError
        nil
      end
    RUBY
    build!
  end

  def test_rejects_absolute_settings_write_inside_unrelated_module
    ["module Helper", "class Helper", "class << Object.new"].each do |scope|
      write("app/route.rb", <<~RUBY)
        module RootRoute
          SETTINGS = {cache_control: "public"}
          def self.get(_request); Response.text("ok"); end
        end
        #{scope}
          ::RootRoute::SETTINGS = {cache_control: "no-store"}
        end
      RUBY
      output, status = build
      refute status.success?, scope
      assert_includes output, "app/route.rb", scope
    end
  end

  def test_unrelated_constant_assignments_are_not_route_settings
    write("app/route.rb", <<~RUBY)
      module RootRoute
        module Other
          SETTINGS = {}
          module RootRoute
            SETTINGS = {}
          end
        end
        OTHER = 1
        OTHER += 1
        Other::SETTINGS = {}
        ::Other::SETTINGS = {}
        def self.other_method
          self::SETTINGS ||= {}
        end
        def self.get(_request); Response.text("ok"); end
      end
    RUBY
    build!
  end
end
