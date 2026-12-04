require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"
require_relative "../framework/rbx"
require_relative "../framework/build_client"

class ClientTest < Minitest::Test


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
      first = FacetClient.mount("é")
      second = FacetClient.mount("second")
      initial = [FacetClient.value(first), FacetClient.value(second)]
      updated = FacetClient.update(first, "🙂é")
      final = [FacetClient.value(first), FacetClient.value(second)]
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
      handle = FacetClient.mount("one")
      puts JSON.generate([FacetClient.value(handle), FacetClient.update(handle, "")])
    RUBY

    assert_equal ["3", "0"], result
  end

  def test_legacy_client_skips_inherited_class_before_plain_owner
    component = <<~RUBY
      class Helper < Object
      end

      class Counter
        def initialize(text)
          @value = text
        end

        def update(text)
          @value = text
        end

        attr_reader :value
      end
    RUBY
    result = run_client(component, <<~RUBY)
      handle = FacetClient.mount("first")
      puts JSON.generate([FacetClient.value(handle), FacetClient.update(handle, "next")])
    RUBY

    assert_equal ["first", "next"], result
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
      handle = FacetClient.mount("🙂")
      puts JSON.generate([FacetClient.value(handle), FacetClient.update(handle, "é")])
    RUBY

    assert_equal ["Rubí: 🙂", "Rubí: é"], result
  end

  def test_event_handler_updates_only_its_instance_and_renders_after_each_event
    source = <<~'RBX'
      module CounterDefaults
        def self.start
          0
        end
      end

      class Counter
        def initialize(value = CounterDefaults.start)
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
    Dir.mktmpdir("facet-event") do |directory|
      browser_output = File.join(directory, "counter.browser.rb")
      compiled = RBX.new(source, "counter.client.rbx").compile_view(client: "counter", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        first = FacetClient.mount(JSON.generate({"value" => 4}))
        second = FacetClient.mount(JSON.generate({"value" => nil}))
        initial = FacetClient.value(first)
        payload = {"type" => "click", "handler" => "increment", "value" => "", "key" => "", "checked" => false}
        updated = FacetClient.update(first, JSON.generate(payload))
        same = FacetClient.update(first, JSON.generate(payload.merge("handler" => "inspect_key", "key" => "Tab")))
        puts JSON.generate([initial.end_with?("5</button>"), updated.end_with?("6</button>"),
                           same == updated, FacetClient.value(second).end_with?("1</button>")])
      RUBY

      assert_equal [true, true, true, true], result
    end
  end

  def test_eventless_browser_view_uses_the_class_that_owns_render
    source = <<~'RBX'
      module LabelText
        def self.format(text)
          "Label: " + text
        end
      end

      class Label
        def initialize(text = "")
          @text = text
        end

        def update(text)
          @text = text
        end

        def label
          LabelText.format(@text)
        end

        def render
          <output>{label}</output>
        end
      end
    RBX
    Dir.mktmpdir("facet-label") do |directory|
      browser_output = File.join(directory, "label.browser.rb")
      compiled = RBX.new(source, "label.client.rbx").compile_view(client: "label", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount("First")
        puts JSON.generate([FacetClient.value(handle), FacetClient.update(handle, "Next")])
      RUBY

      assert_equal ["Label: First", "Label: Next"], result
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
    Dir.mktmpdir("facet-response") do |directory|
      browser_output = File.join(directory, "form.browser.rb")
      compiled = RBX.new(source, "form.client.rbx").compile_view(client: "form", browser_output: browser_output)
      result = run_client(compiled.browser_component, <<~RUBY)
        handle = FacetClient.mount(JSON.generate({"value" => nil}))
        payload = {"type" => "response", "handler" => "submitted"}
        rejected = payload.merge("status" => 422, "body" => ["Try again"])
        saved = payload.merge("status" => 201, "body" => {"id" => 42})
        invalid = JSON.parse(FacetClient.update(handle, JSON.generate(rejected)))
        created = JSON.parse(FacetClient.update(handle, JSON.generate(saved)))
        puts JSON.generate([invalid.fetch("markup").include?("<p>Try again</p>"), invalid.fetch("location"), created.fetch("location")])
      RUBY

      assert_equal [true, "", "/posts/42"], result
    end
  end

  private

  def run_client(source, script, value_method: "value")
    Dir.mktmpdir("facet-client") do |directory|
      component = File.join(directory, "counter.client.rb")
      entry = File.join(directory, "entry.rb")
      if source.is_a?(Facet::BrowserComponent)
        descriptor = source
      else
        File.write(component, source)
        descriptor = Facet::BrowserComponent.from_ruby(component)
        descriptor = descriptor.with(adapter: :label) if value_method == "label"
      end
      Facet::BuildClient.write(descriptor, entry)

      output, status = Open3.capture2e(RbConfig.ruby, "-rjson", "-r", entry, "-e", script)
      assert status.success?, output
      JSON.parse(output)
    end
  end
end
