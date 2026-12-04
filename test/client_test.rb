require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"

class ClientTest < Minitest::Test
  BUILDER = File.expand_path("../framework/build_client.rb", __dir__)

  def test_each_mount_initializes_and_retains_independent_ruby_state
    component = <<~RUBY
      class Counter
        def initialize(text)
          @total = text.length
        end

        def update(text)
          @total += text.length
        end

        def value
          @total
        end
      end
    RUBY
    result = run_client(component, <<~RUBY)
      first = RubyJSXClient.mount("é")
      second = RubyJSXClient.mount("second")
      initial = [RubyJSXClient.value(first), RubyJSXClient.value(second)]
      updated = RubyJSXClient.update(first, "🙂é")
      final = [RubyJSXClient.value(first), RubyJSXClient.value(second)]
      puts JSON.generate([first != second, initial, updated, final])
    RUBY

    assert_equal [true, ["1", "6"], "3", ["3", "6"]], result
  end

  def test_stateless_modules_still_use_their_update_method
    component = <<~RUBY
      module Counter
        def self.update(text)
          text.length
        end
      end
    RUBY
    result = run_client(component, <<~RUBY)
      handle = RubyJSXClient.mount("one")
      puts JSON.generate([RubyJSXClient.value(handle), RubyJSXClient.update(handle, "")])
    RUBY

    assert_equal ["3", "0"], result
  end

  def test_class_label_is_returned_as_text
    component = <<~'RUBY'
      class Label
        def initialize(text)
          @text = text
        end

        def update(text)
          @text = text
        end

        def label
          "Rubí: #{@text}"
        end
      end
    RUBY
    result = run_client(component, <<~RUBY, value_method: "label")
      handle = RubyJSXClient.mount("🙂")
      puts JSON.generate([RubyJSXClient.value(handle), RubyJSXClient.update(handle, "é")])
    RUBY

    assert_equal ["Rubí: 🙂", "Rubí: é"], result
  end

  private

  def run_client(source, script, value_method: "value")
    Dir.mktmpdir("ruby-jsx-client") do |directory|
      component = File.join(directory, "counter.client.rb")
      entry = File.join(directory, "entry.rb")
      File.write(component, source)
      output, status = Open3.capture2e(RbConfig.ruby, BUILDER, component, entry, value_method)
      assert status.success?, output

      output, status = Open3.capture2e(RbConfig.ruby, "-rjson", "-r", entry, "-e", script)
      assert status.success?, output
      JSON.parse(output)
    end
  end
end
