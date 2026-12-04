require "minitest/autorun"
require_relative "../framework/rbx"
require_relative "../framework/html"
require_relative "../framework/response"

class RBXTest < Minitest::Test
  def test_renders_nested_tags_and_components_with_escaped_values
    fragment = render(<<~'RBX')
      module Badge
        def self.render(text:)
          <strong>{text}</strong>
        end
      end

      def self.view
        text = '<script>"&'
        <main title={text}>
          <Badge text={text} /> <input name="title" />
        </main>
      end
    RBX

    assert_equal '<main title="&lt;script&gt;&quot;&amp;"><strong>&lt;script&gt;&quot;&amp;</strong> <input name="title"></main>',
                 fragment.markup
  end

  def test_interpolation_handles_nested_ruby_and_preserves_fragment_arrays
    fragment = render(<<~'RBX')
      def self.view
        children = [HTML::Fragment.new("<em>trusted</em>"), nil, "<unsafe>"]
        <div>{ {key: "}"}[:key] }{children}</div>
      end
    RBX

    assert_equal "<div>}<em>trusted</em>&lt;unsafe&gt;</div>", fragment.markup
  end

  def test_multiline_markup_preserves_the_location_of_following_ruby
    source = <<~'RBX'
      def self.view
        <div>
          <span>{ "é" }</span>
        </div>
        raise "line check"
      end
    RBX

    error = assert_raises(RuntimeError) { render(source) }

    assert_equal "line check", error.message
    assert_match(/fixture\.rbx:5:/, error.backtrace.first)
  end

  def test_rejects_mismatched_tags_with_the_source_location
    source = <<~'RBX'
      def self.view
        <div>
          <span></div>
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source) }

    assert_match(/fixture\.rbx:3: expected content or <\/span>/, error.message)
  end

  def test_rejects_duplicate_attributes
    error = assert_raises(RuntimeError) { compile('<input name="one" name="two" />') }

    assert_match(/fixture\.rbx:1: duplicate attribute name/, error.message)
  end

  def test_client_mount_uses_the_rendered_root_tag
    source = <<~'RBX'
      module Counter
        def self.render
          text = "é"
          return <div class="count"><output>{text}</output></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"), "fixture.client.rbx", 1)

    assert_equal '<div data-ruby-component="counter" class="count"><output>é</output></div>',
                 namespace.const_get(:Counter).render.markup
  end

  def test_client_render_rejects_multiple_root_tags
    source = <<~'RBX'
      module Counter
        def self.render
          <output>One</output>
          <output>Two</output>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source, client: "counter") }

    assert_includes error.message, "client render must end with one root HTML tag"
  end

  def test_client_event_markup_only_emits_a_binding_and_serialized_props
    source = <<~'RBX'
      class Counter
        def initialize(value = 0)
          @count = value
        end

        def increment
          @count += 1
        end

        def render(caption: "Count")
          <button on_click={:increment}>{caption} {@count}</button>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"))
    markup = namespace.const_get(:Counter).render(caption: "Score", value: 3).markup

    assert_includes markup, 'data-ruby-props="{&quot;value&quot;:3,&quot;caption&quot;:&quot;Score&quot;}"'
    assert_includes markup, 'data-ruby-events="click"'
    assert_includes markup, 'data-ruby-on-click="increment">Score 3</button>'
  end

  def test_client_event_rejects_an_unknown_handler
    source = <<~'RBX'
      class Counter
        def render
          <button on_click={:missing}>Click</button>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source, client: "counter") }

    assert_includes error.message, "unknown event handler missing"
  end

  def test_on_response_listens_for_submit_and_keeps_the_native_form_action
    source = <<~'RBX'
      class PostForm
        def render
          <form method="post" action="/posts" on_response={:submitted}></form>
        end

        def submitted(_response)
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "post_form"))
    markup = namespace.const_get(:PostForm).render.markup

    assert_includes markup, 'data-ruby-events="submit"'
    assert_includes markup, 'method="post" action="/posts" data-ruby-on-response="submitted"'
  end

  private

  def compile(source, client: nil)
    RBX.new(source, "fixture.rbx").compile(client: client)
  end

  def render(source)
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    namespace.view
  end
end
