require "minitest/autorun"
require_relative "../../framework/rbx"
require_relative "../../framework/html"
require_relative "../../framework/response"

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

  def test_paired_components_receive_rendered_children
    fragment = render(<<~'RBX')
      module Card
        def self.render(children:)
          <section>{children}</section>
        end
      end
      def self.field(children:)
        <label>{children}</label>
      end
      def self.view
        value = "<&"
        <Card>Before <.Field><b>{value}</b> after</.Field> end</Card>
      end
    RBX
    assert_equal "<section>Before <label><b>&lt;&amp;</b> after</label> end</section>", fragment.markup
  end

  def test_paired_components_receive_one_fragment_even_when_empty
    source = <<~'RBX'
      module Box
        def self.render(children:); children; end
      end
      def self.wrap(children:); children; end
      def self.module_children
        <Box>first <b>bold</b>{"<&"}</Box>
      end
      def self.empty_module_children
        <Box></Box>
      end
      def self.local_children
        <.Wrap>first <b>bold</b>{"<&"}</.Wrap>
      end
      def self.empty_local_children
        <.Wrap></.Wrap>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source))
    %i[module_children local_children].each do |method|
      result = namespace.public_send(method)
      assert_instance_of HTML::Fragment, result
      assert_equal "first <b>bold</b>&lt;&amp;", result.markup
    end
    %i[empty_module_children empty_local_children].each do |method|
      result = namespace.public_send(method)
      assert_instance_of HTML::Fragment, result
      assert_equal "", result.markup
    end
  end

  def test_paired_wrappers_reject_nested_client_components_in_mail
    client = <<~'RBX'
      class Client
        def render
          <button>Client</button>
        end
      end
    RBX
    source = <<~'RBX'
      module Box
        def self.render(children:); children; end
      end
      module Message
        def self.wrap(children:); children; end
        def self.render
          <Box><.Wrap><Client /></.Wrap></Box>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(client, client: "client"))
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    error = assert_raises(RuntimeError) { namespace.const_get(:Message).render }
    assert_match(/mail\.rbx:7: client component <Client> is not allowed in mail views/, error.message)
  end

  def test_mail_paired_children_preserve_nested_fragment_metadata
    source = <<~'RBX'
      module Box
        def self.render(children:); children; end
      end
      module Message
        def self.render
          <Box>{HTML::Fragment.new("<b>safe</b>", nil, {"title" => "Hello"})}</Box>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    result = namespace.const_get(:Message).render
    assert_equal "<b>safe</b>", result.markup
    assert_equal({"title" => "Hello"}, result.metadata)
  end

  def test_paired_children_and_self_closing_defaults
    fragment = render(<<~'RBX')
      module Box
        def self.render(children: "default")
          <div>{children}</div>
        end
      end
      def self.view
        <main><Box /><Box children={"explicit"} /><Box></Box><pre><Box> a
        b </Box></pre></main>
      end
    RBX
    assert_equal "<main><div>default</div><div>explicit</div><div></div><pre><div> a\n  b </div></pre></main>", fragment.markup
  end

  def test_paired_components_reject_explicit_children_and_mismatched_closings
    ["<Box children={1}></Box>", "<.Box children={1}></.Box>"].each do |source|
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:1: paired components cannot specify children/, error.message)
    end
    ["<Box></Other>", "<.Box></.Other>"].each do |source|
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:1: expected content or/, error.message)
    end
  end

  def test_local_function_component_calls_helper_even_when_a_local_shadows_it
    fragment = render(<<~'RBX')
      def self.button(text:)
        <b>{text}</b>
      end

      def self.view
        button = "wrong"
        <main><.Button text={"<&"} /></main>
      end
    RBX

    assert_equal "<main><b>&lt;&amp;</b></main>", fragment.markup
  end

  def test_local_components_use_private_helpers_and_acronym_names
    fragment = render(<<~'RBX')
      class << self
        def view
          <div><.HTTPStatus /><.User2FA /><.HTTP2Server /><.Nothing /><.Defined /></div>
        end

        private

        def http_status; "<&"; end
        def user2_fa; HTML::Fragment.new("<b>ok</b>"); end
        def http2_server; ["!", nil]; end
        def nothing; nil; end
        def defined; "defined"; end
      end
    RBX
    assert_equal "<div>&lt;&amp;<b>ok</b>!defined</div>", fragment.markup
  end

  def test_local_component_rejects_invalid_names_and_props
    %w[button User_A User-Avatar User.Avatar Return Super].each do |name|
      error = assert_raises(RuntimeError) { compile("<.#{name} />") }
      assert_match(/fixture\.rbx:1: invalid local component name/, error.message)
    end
    error = assert_raises(RuntimeError) { compile('<.Button bad-prop="x" />') }
    assert_includes error.message, "invalid component prop bad-prop"
  end

  def test_local_components_render_in_mail_views
    source = <<~'RBX'
      module Message
        def self.label(text:)
          <strong>{text}</strong>
        end
        def self.render
          <div><.Label text={"<&"} /></div>
        end
        def self.standalone
          <.Label text={"<&"} />
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    message = namespace.const_get(:Message)
    assert_equal "<div><strong>&lt;&amp;</strong></div>", message.render.markup
    assert_equal "<strong>&lt;&amp;</strong>", message.standalone.markup
  end

  def test_paired_local_component_preserves_client_events
    source = <<~'RBX'
      class Counter
        def increment; end
        def wrapper(children:)
          <section>{children}</section>
        end
        def render
          <div><.Wrapper><button on_click={:increment}>Go</button></.Wrapper></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"))
    assert_includes namespace.const_get(:Counter).new.render.markup, 'data-ruby-on-click="increment"'
  end

  def test_paired_wrappers_retain_mail_and_builtin_restrictions
    error = assert_raises(RuntimeError) { RBX.new('<.Wrap><script>bad()</script></.Wrap>', 'mail.rbx').compile(mail: :template) }
    assert_match(/mail\.rbx:1: literal script is not allowed/, error.message)
    error = assert_raises(RuntimeError) { compile('<Box><FacetRuntime></FacetRuntime></Box>') }
    assert_match(/FacetRuntime.*self-closing/, error.message)
  end

  def test_local_component_uses_client_instance_state
    source = <<~'RBX'
      class Counter
        def initialize; @count = 1; end
        def increment; @count += 1; end
        def label; @count.to_s; end
        def render
          <div><.Label /></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"))
    counter = namespace.const_get(:Counter)
    assert_includes counter.render.markup, ">1</div>"
    instance = counter.new
    assert_includes instance.render.markup, ">1</div>"
    instance.increment
    assert_includes instance.render.markup, ">2</div>"
  end

  def test_escapes_literal_text_and_attributes_at_build_time
    source = <<~'RBX'
      def self.view
        <p title="café & <draft>" hidden="">Café & "draft" 'today'</p>
      end
    RBX

    compiled = compile(source)
    refute_includes compiled, "HTML.escape("
    refute_includes compiled, "HTML.attribute("
    assert_equal '<p title="café &amp; &lt;draft&gt;" hidden="">Café &amp; &quot;draft&quot; &#39;today&#39;</p>',
                 render(source).markup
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

  def test_leaves_markup_shaped_lines_in_ruby_literals_alone
    fragment = render(<<~'RBX')
      def self.view
        sample = <<~HTML
          <p>Example</p>
        HTML
        label = %q{
          <b>Label</b>
        }
        <p>{sample.chomp}{label.strip}</p>
      end
    RBX

    assert_equal "<p>&lt;p&gt;Example&lt;/p&gt;&lt;b&gt;Label&lt;/b&gt;</p>", fragment.markup
  end

  def test_streaming_lexer_tracks_ruby_context_between_roots
    source = <<~'RBX'
      def self.view
        label = <<~'<label>'
          <b>literal</b>
        <label>
        <p>{number = 6}</p>
        half = number /2
        return <p>{label.chomp}{half}</p>
      end
      __END__
      <invalid markup in data
    RBX

    assert_equal "<p>&lt;b&gt;literal&lt;/b&gt;3</p>", render(source).markup
    assert compile(source).end_with?("__END__\n<invalid markup in data\n")
  end

  def test_import_map_does_not_collide_with_link_markers
    require_relative "../../framework/build/route_paths"
    source = <<~'RBX'
      def self.view
        <div><JavaScriptImportMap /><Link to="/">Home</Link></div>
      end
    RBX
    import_map = '<script type="importmap">{"imports":{"a":"/__facet_rbx_link_0_0__", "b":"/__facet_rbx_link_0_5__"}}</script>'
    routes = BuildRoutePaths.new("/" => [])
    compiled = RBX.new(source, "fixture.rbx").compile(route_paths: routes, javascript_import_map: import_map).server_source
    assert_includes compiled, import_map.dump
  end

  def test_probe_does_not_collide_with_source_or_heredoc_delimiters
    marker = "facetmarkupprobe0z"
    source = <<~RBX
      def self.view
        label = <<~'#{marker}'
          <b>literal</b>
        #{marker}
        <p>{label.chomp}</p>
      end
    RBX

    assert_equal "<p>&lt;b&gt;literal&lt;/b&gt;</p>", render(source).markup
  end

  def test_long_interpolation_keeps_braces_in_multibyte_strings
    text = "é}" * 200
    source = "def self.view\n  <p>{ {label: #{text.dump}}.fetch(:label) }</p>\nend\n"
    assert_equal "<p>#{text}</p>", render(source).markup
  end

  def test_omits_false_boolean_attributes_without_omitting_false_data
    fragment = render(<<~'RBX')
      def self.view
        <input disabled={false} checked={true} required={nil} aria-hidden={false} />
      end
    RBX

    assert_equal '<input checked aria-hidden="false">', fragment.markup
  end

  def test_preserves_preformatted_whitespace_and_escapes_expressions
    fragment = render(<<~'RBX')
      def self.view
        <pre>first
          <code>  second { '<tag>' }</code>
        third</pre>
      end
    RBX

    assert_equal "<pre>first\n    <code>  second &lt;tag&gt;</code>\n  third</pre>", fragment.markup
  end

  def test_preserves_literal_javascript_and_css
    fragment = render(<<~'RBX')
      def self.view
        <main><script>if (count < 2) { console.log("ready"); }</script><style>
          main { color: red; }
        </style></main>
      end
    RBX

    assert_equal "<main><script>if (count < 2) { console.log(\"ready\"); }</script><style>\n    main { color: red; }\n  </style></main>", fragment.markup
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
      class Counter
        def render
          text = "é"
          return <div class="count"><output>{text}</output></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"), "fixture.client.rbx", 1)

    markup = namespace.const_get(:Counter).render.markup
    assert_match(/\A<div data-ruby-component="counter"/, markup)
    assert_includes markup, 'class="count"><output>é</output></div>'
  end

  def test_client_refs_render_on_root_and_descendants_in_initial_html
    source = <<~'RBX'
      class RefForm
        def render
          <form ref={:form}><input ref={:title} /></form>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "ref_form"))
    markup = namespace.const_get(:RefForm).render.markup
    assert_includes markup, 'data-ruby-ref="form"'
    assert_includes markup, 'data-ruby-ref="title"'
  end

  def test_client_render_rejects_multiple_root_tags
    source = <<~'RBX'
      class Counter
        def render
          <output>One</output>
          <output>Two</output>
        end
      end
    RBX

    error = assert_raises(RuntimeError) { compile(source, client: "counter") }

    assert_includes error.message, "client render must end with one root HTML tag"
  end

  def test_client_render_rejects_local_component_as_root
    source = <<~'RBX'
      class Counter
        def label
          <div>Count</div>
        end
        def render
          <.Label />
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

  def test_event_client_resolves_defaults_on_the_instance_and_serializes_them
    source = <<~'RBX'
      class Counter
        def initialize(value = "Count")
          @caption = value
        end

        def increment
        end

        def render(caption: @caption, hint: caption.to_s + "!")
          <button on_click={:increment}>{caption} {hint}</button>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "counter"))
    counter = namespace.const_get(:Counter)
    default = counter.render(value: "Total").markup
    explicit = counter.render(value: "Total", caption: nil).markup

    assert_includes default, '&quot;caption&quot;:&quot;Total&quot;,&quot;hint&quot;:&quot;Total!&quot;'
    assert_includes default, '>Total Total!</button>'
    assert_includes explicit, '&quot;caption&quot;:null,&quot;hint&quot;:&quot;!&quot;'
  end

  def test_eventless_client_resolves_defaults_on_the_instance
    source = <<~'RBX'
      class Badge
        def initialize(value = "Count")
          @caption = value
        end

        def render(caption: @caption)
          <output>{caption}</output>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "badge"))

    assert_includes namespace.const_get(:Badge).render(value: "Total").markup, ">Total</output>"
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

  def test_form_request_start_is_a_zero_argument_hook
    source = <<~'RBX'
      class PostForm
        def saving; end
        def submitted(response); end
        def render
          <form method="post" on_request_start={:saving} on_response={:submitted}></form>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "post_form"))
    markup = namespace.const_get(:PostForm).render.markup
    assert_includes markup, 'data-ruby-form-request-start="saving"'
    assert_includes markup, 'data-ruby-events="submit"'
    assert_raises(RuntimeError) { compile(source.sub('def saving;', 'def saving(event);'), client: "post_form") }
    assert_raises(RuntimeError) { compile(source.sub(':saving', ':missing'), client: "post_form") }
    assert_raises(RuntimeError) { compile(source.sub(':saving', 'callback'), client: "post_form") }
    assert_raises(RuntimeError) { compile(source.sub(' on_response={:submitted}', ''), client: "post_form") }
    assert_raises(RuntimeError) { compile(source.sub('<form ', '<div ').sub('</form>', '</div>'), client: "post_form") }
  end

  def test_form_request_start_hook_and_hyphenated_custom_event_are_distinct
    source = <<~'RBX'
      class Form
        def saving; end
        def custom(event); end
        def submitted(response); end
        def render
          <form on_request-start={:custom} on_request_start={:saving} on_response={:submitted}></form>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "form"))
    markup = namespace.const_get(:Form).render.markup
    assert_includes markup, 'data-ruby-events="request-start submit"'
    assert_includes markup, 'data-ruby-on-request-start="custom"'
    assert_includes markup, 'data-ruby-form-request-start="saving"'
  end

  def test_client_adapter_serializes_options_and_uses_local_event_bindings
    source = <<~'RBX'
      class Preview
        def copied(event)
        end

        def render
          <div>
            <section on_copied={:copied} js_adapter="markdown_preview" options={{"source" => '<" &>'}}></section>
            <button on_click={:copied}>Copy</button>
          </div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source, client: "preview"))
    markup = namespace.const_get(:Preview).render.markup

    assert_includes markup, 'data-ruby-adapter="markdown_preview"'
    assert_includes markup, 'data-ruby-adapter-options="{&quot;source&quot;:&quot;&lt;\&quot; &amp;&gt;&quot;}"'
    assert_includes markup, 'data-ruby-adapter-on-copied="copied"'
    assert_includes markup, 'data-ruby-events="click"'
    assert_includes markup, 'data-ruby-on-click="copied"'
  end

  def test_client_adapter_name_must_be_a_safe_literal
    ['"../preview"', '{name}', '"UpperCase"'].each do |name|
      source = "class Preview\n def render\n  <div js_adapter=#{name}></div>\n end\nend"
      error = assert_raises(RuntimeError) { compile(source, client: "preview") }

      assert_includes error.message, "js_adapter expects a literal adapter name"
    end
  end

  def test_bare_boolean_html_attribute_is_replaced_by_later_spread
    fragment = render(<<~'RBX')
      def self.view
        <input disabled {**{disabled: false}} />
      end
    RBX

    assert_equal '<input>', fragment.markup
  end

  def test_bare_boolean_html_attributes_are_true_and_case_insensitive
    fragment = render(<<~'RBX')
      def self.view
        <input disabled CHECKED title="x" {**{checked: false}} />
      end
    RBX

    assert_equal '<input disabled title="x">', fragment.markup
  end

  def test_bare_boolean_html_attribute_replaces_earlier_spread
    fragment = render(<<~'RBX')
      def self.view
        <input {**{disabled: false, checked: true}} disabled />
      end
    RBX

    assert_equal '<input disabled checked>', fragment.markup
  end

  def test_bare_attributes_require_boolean_html_names_and_values_elsewhere
    ['<div title>', '<Box disabled />', '<Metadata disabled />'].each do |markup|
      source = "def self.view\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:2:/, error.message)
    end
  end

  def test_renders_attribute_spreads_with_explicit_attributes_and_whitespace
    fragment = render(<<~'RBX')
      def self.view
        attrs = {"id" => "post", class: "card", disabled: true}
        more = {:title => "Second"}
        <div { **attrs } data-kind="entry" {** more }>Body</div>
      end
    RBX

    assert_equal '<div id="post" class="card" disabled data-kind="entry" title="Second">Body</div>', fragment.markup
  end

  def test_rejects_malformed_attribute_spreads_at_compile_time
    [
      "{key: value}",
      "{**attrs, id: \"x\"}",
      "{**attrs,}",
      "{**attrs # comment\n}",
      "{# comment\n**attrs}",
      "{**attrs;}",
      "{**; attrs}",
      "{}",
      "{**}"
    ].each do |spread|
      source = "def self.view\n  attrs = {}\n  <div #{spread}></div>\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:3:/, error.message, spread)
    end
  end

  def test_attribute_spread_accepts_only_a_hash_or_nil
    fragment = render("def self.view\n  attrs = nil\n  <div title=\"x\" {**attrs}></div>\nend\n")
    assert_equal '<div title="x"></div>', fragment.markup

    error = assert_raises(RuntimeError) { render("def self.view\n  <div {**42}></div>\nend\n") }
    assert_match(/div/, error.message)
    assert_match(/42/, error.message)

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        def self.view
          value = Object.new
          def value.to_hash; {"id" => "wrong"}; end
          <div {**value}></div>
        end
      RBX
    end
    assert_match(/div/, error.message)
    assert_match(/#<Object/, error.message)
  end

  def test_attribute_spread_validates_keys_and_attribute_names
    fragment = render(<<~'RBX')
      def self.view
        attrs = {"aria-label" => "x", _custom: "y", "xml:lang" => "z"}
        <div {**attrs}></div>
      end
    RBX
    assert_equal '<div aria-label="x" _custom="y" xml:lang="z"></div>', fragment.markup

    [1, nil, :"bad key", "1bad", "bad name", "bad=name", "café"].each do |key|
      source = "def self.view\n  attrs = {#{key.inspect} => \"x\"}\n  <div {**attrs}></div>\nend\n"
      error = assert_raises(RuntimeError) { render(source) }
      assert_match(/div/, error.message, key.inspect)
      assert_includes error.message, key.to_s, key.inspect
    end
  end

  def test_attribute_spreads_merge_case_insensitively_and_keep_first_position
    fragment = render(<<~'RBX')
      def self.view
        first = {"ID" => "old", "class" => "one", "data-x" => 1}
        second = {"id" => "new", "CLASS" => "two"}
        <div {**first} data-x="explicit" {**second} title="t"></div>
      end
    RBX
    assert_equal '<div id="new" CLASS="two" data-x="explicit" title="t"></div>', fragment.markup

    fragment = render(<<~'RBX')
      def self.view
        <div ID="old" {**{"id" => "new", "ID" => "latest"}}></div>
      end
    RBX
    assert_equal '<div ID="latest"></div>', fragment.markup
  end

  def test_attribute_spreads_replace_values_without_merging_class_or_style
    fragment = render(<<~'RBX')
      def self.view
        spread = {"class" => "spread", "style" => "color:red", "title" => "old", "id" => "x"}
        empty = {}
        <div style="display:block" {**spread} {**empty} title={nil} class="final"></div>
      end
    RBX
    assert_equal '<div style="color:red" class="final" title="" id="x"></div>', fragment.markup
  end

  def test_attribute_spreads_use_html_attribute_rendering_rules
    fragment = render(<<~'RBX')
      def self.view
        attrs = {
          "title" => "<a & \"b\" 'c'>",
          "data-nil" => nil,
          "CHECKED" => true,
          "disabled" => false,
          "required" => nil,
          "open" => "",
          "autofocus" => 0,
          "data-false" => false
        }
        <div {**attrs}></div>
      end
    RBX
    assert_equal '<div title="&lt;a &amp; &quot;b&quot; &#39;c&#39;&gt;" data-nil="" CHECKED open="" autofocus="0" data-false="false"></div>', fragment.markup
  end

  def test_attribute_spreads_reject_reserved_and_handler_names
    %w[on ONLOAD on_click once key KEY ref REF js_adapter JS_ADAPTER options OPTIONS
       data-ruby-component DATA-RUBY-x Data-Ruby-foo].each do |name|
      source = "def self.view\n  attrs = {#{name.dump} => \"x\"}\n  <div {**attrs}></div>\nend\n"
      error = assert_raises(RuntimeError) { render(source) }
      assert_match(/div/, error.message, name)
      assert_includes error.message, name, name
    end
  end

  def test_rejects_duplicate_html_attributes_case_insensitively_across_spreads
    ['<input name="one" NAME="two" />', '<input id="a" {**attrs} ID="b" />'].each do |markup|
      source = "def self.view\n  attrs = {}\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:3: duplicate attribute/, error.message)
    end
  end

  def test_builtin_tags_reject_attribute_spreads_at_compile_time
    {
      'Link' => '<Link to="/" {**attrs}>Home</Link>',
      'Metadata' => '<Metadata {**attrs} />',
      'FacetRuntime' => '<FacetRuntime {**attrs} />',
      'JavaScriptImportMap' => '<JavaScriptImportMap {**attrs} />'
    }.each do |tag, markup|
      source = "def self.view\n  attrs = {}\n  #{markup}\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }
      assert_match(/fixture\.rbx:3:/, error.message, tag)
      assert_match(/#{tag}/, error.message, tag)
    end
  end

  def test_attribute_spreads_evaluate_once_in_source_order
    source = <<~'RBX'
      def self.view
        $spread_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <div id={value.call(:id, "a")} {**value.call(:one, {"class" => "c"})} title={value.call(:title, "t")} {**value.call(:two, {"id" => "b"})}></div>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    fragment = namespace.view

    assert_equal '<div id="b" class="c" title="t"></div>', fragment.markup
    assert_equal %i[id one title two], $spread_calls
  end

  def test_attribute_spread_raises_at_invalid_entry_and_skips_later_expressions
    source = <<~'RBX'
      def self.view
        $spread_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <div {**value.call(:first, {"id" => "1"})} title={value.call(:explicit, "t")} {**value.call(:bad, {1 => "x"})} hidden={value.call(:after, true)}></div>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    error = assert_raises(RuntimeError) { namespace.view }

    assert_match(/div/, error.message)
    assert_equal %i[first explicit bad], $spread_calls
  end

  def test_mail_views_escape_attribute_spread_values
    source = <<~'RBX'
      module Message
        def self.render
          attrs = {"title" => '<script>alert("x")</script> & "q"'}
          <div {**attrs} disabled={false}></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    result = namespace.const_get(:Message).render

    assert_equal '<div title="&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &quot;q&quot;"></div>', result.markup
  end

  def test_component_spreads_merge_module_and_local_props_in_source_order
    fragment = render(<<~'RBX')
      module Card
        def self.render(title:, **props)
          <section class={props[:class]} style={props[:style]} data-title={title}></section>
        end
      end

      def self.field(label:, hint: nil)
        <label data-label={label}>{hint}</label>
      end

      def self.view
        first = {"class" => "spread", "style" => "color:red", "title" => "old"}
        second = {:style => "display:block", "title" => "new"}
        <div>
          <Card title="explicit" {**first} {**second} />
          <Card {**first} class="final" />
          <.Field {**{label: "old"}} label="explicit" {**{hint: "hint"}} />
        </div>
      end
    RBX

    assert_equal '<div><section class="spread" style="display:block" data-title="new"></section>' \
                 '<section class="final" style="color:red" data-title="old"></section>' \
                 '<label data-label="explicit">hint</label></div>',
                 fragment.markup
  end

  def test_component_spreads_use_exact_prop_names_and_symbol_keys
    fragment = render(<<~'RBX')
      module Exact
        def self.render(fooBar:, foobar:, title: "default", count: 0)
          <p data-camel={fooBar} data-lower={foobar} data-title={title.nil? ? "nil" : title} data-count={count}>{fooBar}/{foobar}</p>
        end
      end

      def self.view
        <main>
          <Exact fooBar="A" foobar="b" />
          <Exact {**{"fooBar" => "one", :fooBar => "two", "foobar" => "lower", "title" => "first", :title => "second", "count" => 1}} {**{"count" => 2}} {**{"title" => nil}} />
        </main>
      end
    RBX

    assert_equal '<main><p data-camel="A" data-lower="b" data-title="default" data-count="0">A/b</p>' \
                 '<p data-camel="two" data-lower="lower" data-title="nil" data-count="2">two/lower</p></main>',
                 fragment.markup
  end

  def test_explicit_component_props_compare_exactly_at_compile_time
    error = assert_raises(RuntimeError) { compile('<Card title="a" title="b" />') }
    assert_match(/fixture\.rbx:1: duplicate attribute title/, error.message)

    fragment = render(<<~'RBX')
      module Exact
        def self.render(fooBar:, foobar:)
          <p>{fooBar}/{foobar}</p>
        end
      end

      def self.view
        <Exact fooBar="camel" foobar="lower" />
      end
    RBX
    assert_equal '<p>camel/lower</p>', fragment.markup
  end

  def test_component_spread_accepts_only_a_hash_or_nil
    fragment = render(<<~'RBX')
      module Card
        def self.render(title: nil)
          <p>{title}</p>
        end
      end

      def self.view
        attrs = nil
        <Card title="ok" {**attrs} />
      end
    RBX
    assert_equal '<p>ok</p>', fragment.markup

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end

        def self.view
          <Card {**42} />
        end
      RBX
    end
    assert_match(/Card/, error.message)
    assert_match(/42/, error.message)

    error = assert_raises(RuntimeError) do
      render(<<~'RBX')
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end

        def self.view
          value = Object.new
          def value.to_hash; {"title" => "wrong"}; end
          <Card {**value} />
        end
      RBX
    end
    assert_match(/Card/, error.message)
    assert_match(/#<Object/, error.message)
  end

  def test_component_spread_validates_keys_and_prop_names
    fragment = render(<<~'RBX')
      module Card
        def self.render(fooBar:, _custom: nil)
          <p data-camel={fooBar} data-custom={_custom}></p>
        end
      end

      def self.view
        <Card {**{"fooBar" => "value", "_custom" => "ok"}} />
      end
    RBX
    assert_equal '<p data-camel="value" data-custom="ok"></p>', fragment.markup

    [1, nil, :"bad key", "Upper", "1bad", "bad-name", "bad name", "café"].each do |key|
      source = <<~RBX
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end
        def self.view
          attrs = {#{key.inspect} => "x"}
          <Card {**attrs} />
        end
      RBX
      error = assert_raises(RuntimeError, key.inspect) { render(source) }
      assert_match(/Card/, error.message, key.inspect)
      assert_includes error.message, key.to_s, key.inspect
    end

    ["key", :key].each do |key|
      source = <<~RBX
        module Card
          def self.render(**props)
            <p>ok</p>
          end
        end
        def self.view
          attrs = {#{key.inspect} => "x"}
          <Card {**attrs} />
        end
      RBX
      error = assert_raises(RuntimeError, key.inspect) { render(source) }
      assert_match(/Card/, error.message, key.inspect)
      assert_includes error.message, "key", key.inspect
    end
  end

  def test_component_spread_evaluates_once_left_to_right_and_stops_on_invalid_entry
    source = <<~'RBX'
      module Card
        def self.render(**props)
          $spread_component_calls << props
          <p>{props[:title]}</p>
        end
      end

      def self.view
        $spread_calls = []
        $spread_component_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <Card title={value.call(:explicit, "t")} {**value.call(:one, {"id" => 1})} {**value.call(:two, {"title" => "final"})} />
      end

      def self.bad_view
        $spread_calls = []
        $spread_component_calls = []
        value = ->(label, result) { $spread_calls << label; result }
        <Card title={value.call(:explicit, "t")} {**value.call(:first, {"id" => 1})} {**value.call(:bad, {1 => "x"})} id={value.call(:after, "no")} />
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)

    assert_equal '<p>final</p>', namespace.view.markup
    assert_equal %i[explicit one two], $spread_calls
    assert_equal [{ title: "final", id: 1 }], $spread_component_calls

    error = assert_raises(RuntimeError) { namespace.bad_view }
    assert_match(/Card/, error.message)
    assert_includes error.message, "1"
    assert_equal %i[explicit first bad], $spread_calls
    assert_empty $spread_component_calls
  end

  def test_paired_components_supply_spread_props_before_children
    source = <<~'RBX'
      module Box
        def self.render(title:, children:)
          <section data-title={title}>{children}</section>
        end
      end

      def self.wrap(title:, children:)
        <article data-title={title}>{children}</article>
      end

      def self.view
        $paired_order = []
        value = ->(label, result) { $paired_order << label; result }
        <main>
          <Box title={value.call(:explicit, "a")} {**value.call(:spread, {"title" => "b"})}>{value.call(:child, "kid")}</Box>
          <.Wrap {**value.call(:local_spread, {"title" => "local"})}>{value.call(:local_child, "<b>")}</.Wrap>
        </main>
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)

    assert_equal '<main><section data-title="b">kid</section><article data-title="local">&lt;b&gt;</article></main>',
                 namespace.view.markup
    assert_equal %i[explicit spread child local_spread local_child], $paired_order
  end

  def test_paired_component_children_from_spread_fail_at_render_time
    ['{"children" => nil}', '{children: "x"}', '{"children" => "x"}'].each do |spread|
      source = <<~RBX
        module Box
          def self.render(children: nil)
            $paired_component_calls << children
            <section>{children}</section>
          end
        end

        def self.view
          $paired_calls = []
          $paired_component_calls = []
          value = ->(label, result) { $paired_calls << label; result }
          <Box {**value.call(:first, {"title" => "x"})} {**value.call(:spread, #{spread})} {**value.call(:after, {"id" => 1})}>{value.call(:child, "kid")}</Box>
        end
      RBX
      namespace = Module.new
      namespace.module_eval(compile(source), "fixture.rbx", 1)

      error = assert_raises(RuntimeError) { namespace.view }
      assert_match(/Box/, error.message)
      assert_includes error.message, "children"
      assert_equal %i[first spread], $paired_calls
      assert_empty $paired_component_calls
    end
  end

  def test_paired_component_explicit_children_still_rejected_with_spreads
    source = "def self.view\n  attrs = {}\n  <Box {**attrs} children={1}></Box>\nend\n"
    error = assert_raises(RuntimeError) { compile(source) }
    assert_match(/fixture\.rbx:3: paired components cannot specify children/, error.message)
  end

  def test_self_closing_component_accepts_children_from_spread
    fragment = render(<<~'RBX')
      module Box
        def self.render(children: "default")
          <div>{children}</div>
        end
      end

      def self.view
        <main><Box {**{children: "<&"}} /><Box children="explicit" /></main>
      end
    RBX

    assert_equal "<main><div>&lt;&amp;</div><div>explicit</div></main>", fragment.markup
  end

  def test_component_tags_use_the_same_spread_syntax_validation
    ["{**attrs, title: \"x\"}", "{**attrs,}", "{**attrs;}", "{**}"].each do |spread|
      source = "def self.view\n  attrs = {}\n  <Card #{spread} />\nend\n"
      error = assert_raises(RuntimeError) { compile(source) }

      assert_match(/fixture\.rbx:3:/, error.message, spread)
    end
  end

  def test_mail_views_support_component_spreads_and_keep_client_restrictions
    source = <<~'RBX'
      module Box
        def self.render(title:, children: nil)
          <section title={title}>{children}</section>
        end
      end

      module Message
        def self.label(text:)
          <strong>{text}</strong>
        end

        def self.render
          box_attrs = {"title" => "Hello"}
          label_attrs = {"text" => "<&"}
          <div><Box {**box_attrs}>Body</Box><.Label {**label_attrs} /></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(RBX.new(source, "mail.rbx").compile(mail: :template).server_source)
    result = namespace.const_get(:Message).render
    assert_equal '<div><section title="Hello">Body</section><strong>&lt;&amp;</strong></div>', result.markup

    client = <<~'RBX'
      class Client
        def render
          <button>Client</button>
        end
      end
    RBX
    mail = <<~'RBX'
      module Message
        def self.render
          attrs = {}
          <div><Client {**attrs} /></div>
        end
      end
    RBX
    namespace = Module.new
    namespace.module_eval(compile(client, client: "client"))
    namespace.module_eval(RBX.new(mail, "mail.rbx").compile(mail: :template).server_source)
    error = assert_raises(RuntimeError) { namespace.const_get(:Message).render }
    assert_match(/mail\.rbx:4: client component <Client> is not allowed in mail views/, error.message)
  end

  private

  def compile(source, client: nil)
    RBX.new(source, "fixture.rbx").compile(client: client).server_source
  end

  def render(source)
    namespace = Module.new
    namespace.module_eval(compile(source), "fixture.rbx", 1)
    namespace.view
  end
end
