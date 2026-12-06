require "prism"
require "ripper"
require "strscan"
require_relative "browser_component"
require_relative "html"
require_relative "rbx_styles"

# RBX expressions begin at the start of a Ruby line, optionally after "return".
# The rest of the file is ordinary Ruby. Tags may span several lines.
class RBX
  VOID = %w[area base br col embed hr img input link meta param source track wbr].freeze
  RAW_TEXT = %w[script style].freeze

  def initialize(source, path)
    @source = source
    @path = path
    @input = StringScanner.new(source)
    @line_number = 1
    @line_offset = 0
    @handlers = []
    @request_start_handlers = []
    @events = []
  end

  Compilation = Data.define(:server_source, :browser_component)

  def compile(client: nil, browser_output: nil, resolve_css: nil, javascript_import_map: "", mail: nil, route_paths: nil, &resolve_import)
    @client = client
    @javascript_import_map = javascript_import_map
    @mail = mail
    output, roots = lower_markup
    parsed = Prism.parse(output)
    unless parsed.success?
      diagnostic = parsed.errors.first
      raise "#{@path}:#{diagnostic.location.start_line}: #{diagnostic.message}"
    end

    route_paths.validate(parsed.value, @path, rbx: true) if route_paths && !client
    edits = Styles.new(@path, resolve_css).edits(parsed.value)
    edits.concat(import_edits(parsed.value, &resolve_import)) if resolve_import
    edits.concat(mail_render_edits(parsed.value)) if mail == :template
    if client
      owner, render = client_render(parsed.value)
      component = Facet::BrowserComponent.new(client, browser_output, owner.constant_path.slice) if browser_output
      client_view_edits(owner, render, roots, client, output, edits, browser_output)
    end
    Compilation.new(apply_edits(output, edits), component)
  end

  private

  def apply_edits(output, edits)
    bytes = output.b
    edits.sort_by { |offset, length, _replacement| [offset, length] }.reverse_each do |offset, length, replacement|
      bytes[offset, length] = replacement.b
    end
    bytes.force_encoding(output.encoding)
  end

  def edited_source(location, edits)
    start = location.start_offset
    replacements = edits.filter_map do |offset, length, replacement|
      [offset - start, length, replacement] if offset >= start && offset + length <= location.end_offset
    end
    apply_edits(location.slice, replacements)
  end

  def lower_markup
    output = +""
    roots = {}
    # The lexer distinguishes Ruby code from literals and other non-code text.
    lexer = MarkupLexer.new(@source) do |stream|
      until @input.eos?
        prefix = @input.check(/[ \t]*(?:return[ \t]+)?(?=<[A-Za-z])/)
        if prefix && stream.markup?
          @input.pos += prefix.bytesize
          start_line = line
          @markup_line = start_line
          output << prefix
          roots[output.bytesize] = @input.check(/<[A-Za-z][\w-]*/)
          markup = element
          output << markup
          output << "\n" * (line - start_line - markup.count("\n"))
          tail = @input.scan(/[ \t]*(?:#[^\n]*)?(?:\n|\z)/)
          error("expected end of line after markup") unless tail
          output << tail
          stream.markup(markup)
        else
          source_line = @input.scan(/[^\n]*\n|[^\n]+\z/)
          output << source_line
          stream.source(source_line)
        end
      end
    end
    lexer.parse
    output << @input.rest # Ripper stops reading at __END__.
    [output, roots]
  end

  class MarkupLexer < Ripper
    def initialize(source, &input)
      @lines = Enumerator.new do |lines|
        @writer = lines
        input.call(self)
      end
      # Pick a short identifier absent from the input, including heredoc delimiters.
      taken = source.scan(/facetmarkupprobe[0-9]+z/).to_h { |token| [token, true] }
      suffix = 0
      suffix += 1 while taken.key?("facetmarkupprobe#{suffix}z")
      @probe = "facetmarkupprobe#{suffix}z"
      super(self)
    end

    def gets
      @lines.next
    rescue StopIteration
      nil
    end

    def markup?
      @in_code = false
      @writer << @probe + "\n"
      @in_code
    end

    def source(line)
      @writer << line
    end

    def markup(markup)
      # Continue the probe expression so Ripper sees locals introduced by it.
      ".itself(#{markup})\n".each_line { |line| @writer << line }
    end

    def on_ident(token)
      @in_code = true if token == @probe
    end
  end
  private_constant :MarkupLexer

  def import_edits(program)
    replacements = []
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :require_relative

      arguments = node.arguments&.arguments || []
      literal = arguments.first
      unless arguments.length == 1 && literal.is_a?(Prism::StringNode)
        raise "#{@path}:#{node.location.start_line}: require_relative needs a literal path in RBX"
      end

      location = literal.location
      resolved = yield(literal.unescaped, location.start_line)
      replacements << [location.start_offset, location.length, resolved.dump]
    end
    replacements
  end

  def mail_render_edits(program)
    edits = []
    pending = [program]
    until pending.empty?
      node = pending.pop
      pending.concat(node.compact_child_nodes)
      next unless node.is_a?(Prism::DefNode) && node.name == :render

      previous = "__facet_previous_mail_render"
      previous += "_" while node.locals.include?(previous.to_sym)
      # Preserve any rescue or ensure clauses already in the render body.
      start = "; #{previous} = ::Fiber[:facet_mail_render]; ::Fiber[:facet_mail_render] = true; begin; "
      finish = "; end; ensure; ::Fiber[:facet_mail_render] = #{previous}; "
      # Default arguments run before the method body establishes the mail scope.
      if (parameters = node.parameters)
        defaults = parameters.optionals + parameters.keywords.grep(Prism::OptionalKeywordParameterNode)
        defaults.each do |parameter|
          location = parameter.value.location
          edits << [location.start_offset, 0, "(begin#{start}"]
          edits << [location.end_offset, 0, finish + "end)"]
        end
      end

      if node.equal_loc
        edits << [node.equal_loc.start_offset, node.equal_loc.length, start]
        edits << [node.location.end_offset, 0, finish + "end"]
      else
        header = node.rparen_loc || node.parameters&.location || node.name_loc
        edits << [header.end_offset, 0, start]
        edits << [node.end_keyword_loc.start_offset, 0, finish]
      end
    end
    edits
  end

  def client_render(program)
    renders = program.statements.body.grep(Prism::ClassNode).flat_map do |owner|
      next [] unless owner.body.is_a?(Prism::StatementsNode)

      owner.body.body.grep(Prism::DefNode).filter_map do |method|
        [owner, method] if method.name == :render && method.receiver.nil?
      end
    end
    owner, render = renders.first
    unless renders.length == 1 && render.body.is_a?(Prism::StatementsNode)
      raise "#{@path}: a client view needs one class with an instance render method"
    end
    [owner, render]
  end

  def render_keywords(render)
    keywords = render.parameters&.keywords || []
    if (render.parameters && render.parameters.compact_child_nodes != keywords) || keywords.any? { |prop| prop.name == :value }
      raise "#{@path}:#{render.location.start_line}: client render takes keyword props other than value"
    end
    keywords
  end

  def client_view_edits(owner, render, roots, client, output, edits, browser_output)
    methods = owner.body.body.grep(Prism::DefNode).select { |method| method.receiver.nil? }.to_h { |method| [method.name, method] }
    methods.each_value do |method|
      pending = [method]
      until pending.empty?
        node = pending.pop
        pending.concat(node.compact_child_nodes)
        next unless node.is_a?(Prism::CallNode) && [:get, :post].include?(node.name)
        receiver = node.receiver
        next unless receiver.is_a?(Prism::CallNode) && receiver.name == :request &&
          receiver.arguments.nil? && (receiver.receiver.nil? || receiver.receiver.is_a?(Prism::SelfNode))

        verb = node.name.to_s
        args = node.arguments&.arguments || []
        options = args.last
        unless args.size == 2 && options.is_a?(Prism::KeywordHashNode)
          raise "#{@path}:#{node.location.start_line}: request.#{verb} expects a URL and keyword options"
        end
        values = {}
        options.elements.each do |option|
          unless option.is_a?(Prism::AssocNode) && option.key.is_a?(Prism::SymbolNode) &&
              (verb == "get" ? %w[as query on_response slot] : %w[fields on_response slot]).include?(option.key.unescaped)
            raise "#{@path}:#{node.location.start_line}: unsupported request.#{verb} keyword"
          end
          values[option.key.unescaped] = option.value
        end
        format = values["as"]
        callback = values["on_response"]
        unless callback.is_a?(Prism::SymbolNode) && (verb == "post" ? values.key?("fields") : (format.is_a?(Prism::SymbolNode) && format.unescaped == "json"))
          raise "#{@path}:#{node.location.start_line}: request.#{verb} requires its options and a literal on_response: callback symbol"
        end
        @handlers << callback.unescaped
      end
    end
    @handlers.uniq.each do |handler|
      raise "#{@path}: unknown event handler #{handler}" unless methods.key?(handler.to_sym)
    end

    @request_start_handlers.each do |handler|
      parameters = methods.fetch(handler.to_sym).parameters
      raise "#{@path}: on_request_start handler #{handler} must take no parameters" if parameters && !parameters.compact_child_nodes.empty?
    end

    mount = mount_edit(render, roots, client)
    mount[2] += ' + HTML.attribute("data-ruby-props", @facet_data)'
    mount[2] += " + HTML.attribute(\"data-ruby-events\", #{@events.uniq.join(' ').dump})"
    edits << mount
    edits << [0, 0, "require \"json\"\n"]
    keywords = render_keywords(render)
    if browser_output
      browser_entry = event_browser_entry(owner, keywords, methods)
      File.write(browser_output, apply_edits(output, edits + [[output.bytesize, 0, browser_entry]]))
    end

    initial_value = "__facet_initial_value"
    initial_value += "_" while keywords.any? { |prop| prop.name.to_s == initial_value }
    parameters = [initial_value, *keywords.map { |prop| edited_source(prop.location, edits) }].join(", ")
    props = keywords.map { |prop| "#{prop.name}: #{prop.name}" }.join(", ")
    values = ['"value" => ' + initial_value, *keywords.map { |prop| "#{prop.name.to_s.dump} => #{prop.name}" }].join(", ")
    edits << [output.bytesize, 0, <<~RUBY]

      class #{owner.constant_path.slice}
        def self.facet_client_component?
          true
        end

        def self.render(value: nil, **props)
          instance = value.nil? ? new : new(value)
          instance.facet_initial_render(value, **props)
        end

        def facet_initial_render(#{parameters})
          @facet_data = JSON.generate({#{values}})
          render(#{props})
        end
      end
    RUBY
  end

  def event_browser_entry(owner, keywords, methods)
    props = keywords.map { |prop| "#{prop.name}: @facet_props.fetch(#{prop.name.to_s.dump})" }.join(", ")
    calls = @handlers.uniq.map do |handler|
      parameters = methods.fetch(handler.to_sym).parameters&.compact_child_nodes || []
      arg = parameters.empty? ? "" : "event"
      "    when #{handler.dump} then #{handler}(#{arg})"
    end.join("\n")
    dispatch = "case handler\n#{calls}\n    end" unless calls.empty?
    mounted = "instance.mounted" if methods.key?(:mounted)
    unmounted = "unmounted" if methods.key?(:unmounted)
    <<~RUBY

      class #{owner.constant_path.slice}
        def self.facet_mount(data)
          props = JSON.parse(data)
          value = props.fetch("value")
          instance = value.nil? ? new : new(value)
          instance.facet_attach(props, data)
          #{mounted}
          instance
        end

        def facet_attach(props, data)
          @facet_request = FacetClientRequest.new
          @facet_focus = FacetClientFocus.new
          @facet_props = props
          @facet_data = data
        end

        def request
          @facet_request
        end

        def ref(name)
          FacetClientRef.new(@facet_focus, name)
        end

        def facet_focus
          @facet_focus.take_command
        end

        def facet_dispatch(handler, event)
          #{dispatch}
        end

        def facet_html
          render(#{props}).markup
        end

        def facet_unmount
          #{unmounted}
        end
      end
    RUBY
  end

  def mount_edit(render, roots, client)
    expression = render.body.body.last
    expression = expression.arguments&.arguments&.first if expression.is_a?(Prism::ReturnNode)
    root_offset = expression&.location&.start_offset
    tag = roots[root_offset]
    roots_in_render = roots.keys.count do |offset|
      offset >= render.body.location.start_offset && offset < render.body.location.end_offset
    end
    unless tag&.match?(/\A<[a-z]/) && roots_in_render == 1
      raise "#{@path}:#{render.location.start_line}: client render must end with one root HTML tag"
    end

    opening = expression.arguments.arguments.first
    opening = opening.receiver while opening.is_a?(Prism::CallNode) && opening.name == :+
    [opening.location.end_offset, 0, " + HTML.attribute(\"data-ruby-component\", #{client.dump})"]
  end

  def element(preserve_whitespace = false)
    expect(/</)
    name = expect(/[A-Za-z][\w-]*/)
    component = name.match?(/\A[A-Z]/)
    link = name == "Link"
    link_line = line if link
    link_padding = "\n" * (link_line - @markup_line) if link
    @markup_line = link_line if link
    script = !component && name.casecmp?("script")
    tag_line = line if script && !@client
    error("literal script is not allowed in mail views") if script && @mail == :template
    tag_line = line if @mail && component
    attributes = []
    until @input.check(%r{\s*/?>})
      expect(/\s+/)
      key = expect(/[A-Za-z_][\w:-]*/)
      expect(/\s*=\s*/)
      quoted = @input.scan(/"[^"]*"/)
      literal = quoted&.slice(1...-1)
      value = literal ? literal.dump : expression
      error("duplicate attribute #{key}") if attributes.any? { |attr, _| attr == key }
      attributes << [key, value, literal]
    end

    closed = expect(%r{\s*/?>}).end_with?("/>")
    if name == "JavaScriptImportMap"
      error("JavaScriptImportMap is not allowed in mail views") if @mail
      error("JavaScriptImportMap requires a server view") if @client
      error("JavaScriptImportMap must be self-closing with no props") unless closed && attributes.empty?
      return "HTML::Fragment.new(#{@javascript_import_map.dump})"
    end

    return link_element(attributes, closed, link_line, link_padding, preserve_whitespace) if link

    if component
      error("components must be self-closing") unless closed
      args = attributes.map do |key, value|
        error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/)
        "#{key}: #{value}"
      end
      if name == "Metadata"
        error("Metadata requires a server view") if @client || @mail
        entries = attributes.map { |key, value| "#{key.dump} => #{value}" }
        return 'HTML::Fragment.new("")' if entries.empty?

        return "HTML::Fragment.new(\"\", nil, {#{entries.join(', ')}})"
      end

      render = "#{name}.render(#{args.join(', ')})"
      return render unless @mail

      diagnostic = "#{@path}:#{tag_line}: client component <#{name}> is not allowed in mail views"
      return "(if #{name}.respond_to?(:facet_client_component?) && ::Fiber[:facet_mail_render] then raise #{diagnostic.dump} else HTML.mail_child(#{render}) end)"
    end

    adapter = attributes.find { |key, _, _| key == "js_adapter" }
    if adapter
      error("js_adapter requires a client component HTML container") unless @client && !VOID.include?(name) && !RAW_TEXT.include?(name)
      unless adapter.last&.match?(/\A[a-z][a-z0-9_]*\z/)
        error("js_adapter expects a literal adapter name using lowercase letters, digits, or underscores")
      end
    end

    if @client && !adapter && attributes.any? { |key, _, _| key == "on_request_start" }
      error("on_request_start requires a form with on_response") unless name == "form" && attributes.any? { |key, _, _| key == "on_response" }
    end

    opening = [("<" + name).dump]
    attributes.each do |key, value, literal|
      if adapter && key == "js_adapter"
        key = "data-ruby-adapter"
      elsif adapter && key == "options"
        key = "data-ruby-adapter-options"
        value = "JSON.generate(#{value})"
        literal = nil
      elsif @client && key == "ref"
        ref_name = value[/\A\(\s*:([a-z_][a-z0-9_]*)\s*\)\z/, 1]
        error("ref expects a literal name symbol") unless ref_name && !literal
        key = "data-ruby-ref"
        value = ref_name.dump + "\n" * value.count("\n")
      elsif @client && key.start_with?("on_")
        handler = value[/\A\(\s*:([a-z_][a-z0-9_]*)\s*\)\z/, 1]
        error("#{key} expects a method symbol") unless handler

        @handlers << handler
        type = key.delete_prefix("on_").tr("_", "-")
        error("invalid event name #{key}") unless type.match?(/\A[a-z][a-z0-9-]*\z/)
        if adapter
          key = "data-ruby-adapter-on-#{type}"
        else
          if type == "response" && name != "form"
            error("on_response can only be used on a form")
          end
          if key == "on_request_start"
            @request_start_handlers << handler
            key = "data-ruby-form-request-start"
          else
            @events << (type == "response" ? "submit" : type)
            key = "data-ruby-on-#{type}"
          end
        end
        value = handler.dump + "\n" * value.count("\n")
      end
      opening << if literal
        HTML.attribute(key, literal).dump
      else
        "HTML.attribute(#{key.dump}, #{value})"
      end
    end
    opening << '">"'
    pieces = opening
    unless VOID.include?(name)
      unless closed
        if RAW_TEXT.include?(name)
          expect(%r{(.*?)</#{Regexp.escape(name)}\s*>}m)
          pieces << @input[1].dump
        else
          pieces.concat(children(name, preserve_whitespace || name == "pre"))
        end
      end
      pieces << ("</" + name + ">").dump
    end

    if captures_child_data?
      diagnostic = "#{@path}:#{tag_line}: literal script is not allowed in mail views" if script
      "HTML.fragment([#{pieces.join(', ')}], #{diagnostic ? diagnostic.dump : 'nil'})"
    elsif script && !@client
      diagnostic = "#{@path}:#{tag_line}: literal script is not allowed in mail views"
      "HTML::Fragment.new(#{pieces.join(' + ')}, #{diagnostic.dump})"
    else
      "HTML::Fragment.new(#{pieces.join(' + ')})"
    end
  end

  def link_element(attributes, closed, link_line, link_padding, preserve_whitespace)
    raise "#{@path}:#{link_line}: Link requires a server web view" if @client || @mail
    raise "#{@path}:#{link_line}: Link must have children and a closing tag" if closed
    raise "#{@path}:#{link_line}: Link requires to" unless attributes.any? { |key, _, _| key == "to" }
    attributes.each { |key, _, _| raise "#{@path}:#{link_line}: Link owns href" if key.downcase == "href" }
    error("js_adapter requires a client component HTML container") if attributes.any? { |key, _, _| key == "js_adapter" }

    entries = attributes.map do |key, value, _literal|
      value = "HTML.attribute(#{key.dump}, #{value})" unless %w[to params query].include?(key)
      "#{key.dump} => #{value}"
    end
    pieces = ["::HTML.link_open({#{entries.join(', ')}})"]
    pieces.concat(children("Link", preserve_whitespace))
    pieces << "</a>".dump
    "#{link_padding}HTML.fragment([#{pieces.join(', ')}], nil)"
  end

  def children(name, preserve_whitespace)
    pieces = []
    wrap_child = captures_child_data? ? "HTML::Child.new" : "HTML.child"
    until @input.scan(%r{</#{Regexp.escape(name)}\s*>})
      if @input.check(/<[A-Za-z]/)
        child = element(preserve_whitespace)
        pieces << "#{wrap_child}(#{child})"
      elsif @input.check(/\{/)
        child = expression
        pieces << "#{wrap_child}(#{child})"
      elsif (literal = @input.scan(/[^<{]+/))
        text = preserve_whitespace ? literal : literal.gsub(/\s+/, " ")
        if preserve_whitespace || !text.strip.empty? || !literal.include?("\n")
          pieces << HTML.escape(text).dump
        end
      else
        error("expected content or </#{name}>")
      end
    end
    pieces
  end

  def captures_child_data?
    !@client && @mail != :template
  end

  def expression
    expect(/\{/)
    start_line = line
    start = @input.pos
    # Ask Prism for just enough Ruby to find the matching brace. Grow the
    # window for long expressions, keeping short interpolations local.
    available = @source.bytesize - start
    length = [128, available].min
    loop do
      depth = 1
      snippet = @source.byteslice(start, length)
      Prism.lex("{" + snippet).value.drop(1).each do |token, _state|
        depth += 1 if %i[BRACE_LEFT LAMBDA_BEGIN].include?(token.type)
        next unless token.type == :BRACE_RIGHT
        depth -= 1
        next unless depth.zero?

        finish = start + token.location.start_offset - 1
        @input.pos = finish + 1
        # Match the source location of Ruby expressions after lowering markup.
        padding = "\n" * (start_line - @markup_line)
        @markup_line = line
        return "(" + padding + @source.byteslice(start...finish) + ")"
      end
      break if length == available
      length = [length * 2, available].min
    end
    error("missing } in Ruby expression")
  end

  def expect(pattern)
    @input.scan(pattern) || error("expected #{pattern.inspect}")
  end

  def line
    @line_number += @source.byteslice(@line_offset...@input.pos).count("\n")
    @line_offset = @input.pos
    @line_number
  end

  def error(message)
    raise "#{@path}:#{line}: #{message}"
  end
end
