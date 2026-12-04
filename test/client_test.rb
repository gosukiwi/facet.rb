require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"
require_relative "../framework/rbx"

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

  def test_event_handler_updates_only_its_instance_and_renders_after_each_event
    source = <<~'RBX'
      class Counter
        def initialize(value = 0)
          @count = value
        end

        def mounted
          @count += 1
        end

        def increment
          @count += 1
        end

        def inspect_key(event)
          @last_key = event.key
        end

        def render
          <button on_click={:increment} on_keydown={:inspect_key}>{@count}</button>
        end
      end
    RBX
    Dir.mktmpdir("ruby-jsx-event") do |directory|
      browser_output = File.join(directory, "counter.browser.rb")
      RBX.new(source, "counter.client.rbx").compile(client: "counter", browser_output: browser_output)
      result = run_client(File.read(browser_output), <<~RUBY, value_method: "label")
        first = RubyJSXClient.mount(JSON.generate({"value" => 4}))
        second = RubyJSXClient.mount(JSON.generate({"value" => nil}))
        initial = RubyJSXClient.value(first)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "key" => "", "checked" => false}
        updated = RubyJSXClient.update(first, JSON.generate(payload))
        same = RubyJSXClient.update(first, JSON.generate(payload.merge("handler" => "inspect_key", "key" => "Tab")))
        puts JSON.generate([initial.end_with?("5</button>"), updated.end_with?("6</button>"),
                           same == updated, RubyJSXClient.value(second).end_with?("1</button>")])
      RUBY

      assert_equal [true, true, true, true], result
    end
  end

  def test_on_response_passes_status_and_json_to_the_component
    source = <<~'RBX'
      class Form
        def initialize(_value = nil)
          @error = ""
        end

        def submitted(response)
          if response.status == 422
            @error = response.body.first
          else
            response.navigate("/posts/#{response.body.fetch('id')}")
          end
        end

        def render
          <form method="post" action="/posts" on_response={:submitted}><p>{@error}</p></form>
        end
      end
    RBX
    Dir.mktmpdir("ruby-jsx-response") do |directory|
      browser_output = File.join(directory, "form.browser.rb")
      RBX.new(source, "form.client.rbx").compile(client: "form", browser_output: browser_output)
      result = run_client(File.read(browser_output), <<~RUBY, value_method: "label")
        handle = RubyJSXClient.mount(JSON.generate({"value" => nil}))
        payload = {"type" => "response", "handler" => "submitted"}
        rejected = payload.merge("status" => 422, "body" => ["Try again"])
        saved = payload.merge("status" => 201, "body" => {"id" => 42})
        invalid = JSON.parse(RubyJSXClient.update(handle, JSON.generate(rejected)))
        created = JSON.parse(RubyJSXClient.update(handle, JSON.generate(saved)))
        puts JSON.generate([invalid.fetch("markup").include?("<p>Try again</p>"), invalid.fetch("location"), created.fetch("location")])
      RUBY

      assert_equal [true, "", "/posts/42"], result
    end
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
