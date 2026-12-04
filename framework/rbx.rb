require "prism"
require "strscan"

# RBX expressions begin at the start of a Ruby line, optionally after "return".
# The rest of the file is ordinary Ruby. Tags may span several lines.
class RBX
  VOID = %w[area base br col embed hr img input link meta param source track wbr].freeze

  def initialize(source, path)
    @source = source
    @path = path
    @input = StringScanner.new(source)
    @handlers = []
    @events = []
  end

  def compile(client: nil, browser_output: nil, &resolve_import)
    @client = client
    output, roots = lower_markup
    parsed = Prism.parse(output)
    unless parsed.success?
      diagnostic = parsed.errors.first
      raise "#{@path}:#{diagnostic.location.start_line}: #{diagnostic.message}"
    end

    edits = resolve_import ? import_edits(parsed.value, &resolve_import) : []
    if client
      owner, render = client_render(parsed.value)
      if @handlers.any?
        event_view_edits(owner, render, roots, client, output, edits, browser_output)
      else
        if browser_output
          view_methods = owner.body.body.grep(Prism::DefNode).select do |method|
            roots.keys.any? { |offset| method.location.start_offset <= offset && offset < method.location.end_offset }
          end
          write_browser_view(browser_output, output, view_methods, edits)
        end
        edits << mount_edit(render, roots, client)
        if render.receiver.nil?
          edits << [output.bytesize, 0, instance_render_entry(owner, render)]
        end
      end
    end
    apply_edits(output, edits)
  end

  private

  def apply_edits(output, edits)
    bytes = output.b
    edits.sort_by(&:first).reverse_each do |offset, length, replacement|
      bytes[offset, length] = replacement.b
    end
    bytes.force_encoding(output.encoding)
  end

  def write_browser_view(path, output, view_methods, edits)
    locations = view_methods.map(&:location)
    browser_edits = edits.reject do |offset, _, _|
      locations.any? { |location| location.start_offset <= offset && offset < location.end_offset }
    end
    locations.each do |location|
      browser_edits << [location.start_offset, location.length, "\n" * (location.end_line - location.start_line)]
    end
    File.write(path, apply_edits(output, browser_edits))
  end

  def lower_markup
    output = +""
    roots = {}
    until @input.eos?
      if (prefix = @input.scan(/[ \t]*(?:return[ \t]+)?(?=<[A-Za-z])/))
        start_line = line
        output << prefix
        roots[output.bytesize] = @input.check(/<[A-Za-z][\w-]*/)
        markup = element
        output << markup
        output << "\n" * (line - start_line - markup.count("\n"))
        tail = @input.scan(/[ \t]*(?:#[^\n]*)?(?:\n|\z)/)
        error("expected end of line after markup") unless tail
        output << tail
      else
        output << @input.scan(/[^\n]*\n|[^\n]+\z/)
      end
    end
    [output, roots]
  end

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

  def client_render(program)
    renders = program.statements.body.flat_map do |declaration|
      next [] unless declaration.is_a?(Prism::ModuleNode) || declaration.is_a?(Prism::ClassNode)

      body = declaration.body
      next [] unless body.is_a?(Prism::StatementsNode)

      body.body.grep(Prism::DefNode).filter_map do |method|
        next unless method.name == :render
        next unless method.receiver.is_a?(Prism::SelfNode) || (method.receiver.nil? && declaration.is_a?(Prism::ClassNode))

        [declaration, method]
      end
    end
    owner, render = renders.first
    unless renders.length == 1 && render.body.is_a?(Prism::StatementsNode)
      raise "#{@path}: a client view needs one render method"
    end
    [owner, render]
  end

  def instance_render_entry(owner, render)
    keywords = render_keywords(render)
    parameters = ["value: nil", *keywords.map { |prop| prop.location.slice }].join(", ")
    props = keywords.map { |prop| "#{prop.name}: #{prop.name}" }.join(", ")
    <<~RUBY

      class #{owner.constant_path.slice}
        def self.render(#{parameters})
          (value.nil? ? new : new(value)).render(#{props})
        end
      end
    RUBY
  end

  def render_keywords(render)
    keywords = render.parameters&.keywords || []
    if (render.parameters && render.parameters.compact_child_nodes != keywords) || keywords.any? { |prop| prop.name == :value }
      raise "#{@path}:#{render.location.start_line}: client render takes keyword props other than value"
    end
    keywords
  end

  def event_view_edits(owner, render, roots, client, output, edits, browser_output)
    raise "#{@path}: event bindings require an instance render method" unless render.receiver.nil?

    methods = owner.body.body.grep(Prism::DefNode).select { |method| method.receiver.nil? }.to_h { |method| [method.name, method] }
    @handlers.uniq.each do |handler|
      raise "#{@path}: unknown event handler #{handler}" unless methods.key?(handler.to_sym)
    end

    mount = mount_edit(render, roots, client)
    mount[2] += ' + HTML.attribute("data-ruby-props", @ruby_jsx_data)'
    mount[2] += " + HTML.attribute(\"data-ruby-events\", #{@events.uniq.join(' ').dump})"
    edits << mount
    edits << [0, 0, "require \"json\"\n"]
    keywords = render_keywords(render)
    if browser_output
      browser_entry = event_browser_entry(owner, keywords, methods)
      File.write(browser_output, apply_edits(output, edits + [[output.bytesize, 0, browser_entry]]))
    end

    parameters = ["value: nil", *keywords.map { |prop| prop.location.slice }].join(", ")
    props = keywords.map { |prop| "#{prop.name}: #{prop.name}" }.join(", ")
    values = [:value, *keywords.map(&:name)].map { |name| "#{name.to_s.dump} => #{name}" }.join(", ")
    edits << [output.bytesize, 0, <<~RUBY]

      class #{owner.constant_path.slice}
        attr_writer :ruby_jsx_data

        def self.render(#{parameters})
          instance = value.nil? ? new : new(value)
          instance.ruby_jsx_data = JSON.generate({#{values}})
          instance.render(#{props})
        end
      end
    RUBY
  end

  def event_browser_entry(owner, keywords, methods)
    props = keywords.map { |prop| "#{prop.name}: @ruby_jsx_props.fetch(#{prop.name.to_s.dump})" }.join(", ")
    calls = @handlers.uniq.map do |handler|
      parameters = methods.fetch(handler.to_sym).parameters&.compact_child_nodes || []
      arg = parameters.empty? ? "" : "event"
      "    when #{handler.dump} then #{handler}(#{arg})"
    end.join("\n")
    mounted = "instance.mounted" if methods.key?(:mounted)
    unmounted = "unmounted" if methods.key?(:unmounted)
    <<~RUBY

      class #{owner.constant_path.slice}
        def self.ruby_jsx_mount(data)
          props = JSON.parse(data)
          value = props.fetch("value")
          instance = value.nil? ? new : new(value)
          instance.ruby_jsx_attach(props, data)
          #{mounted}
          instance
        end

        def ruby_jsx_attach(props, data)
          @ruby_jsx_props = props
          @ruby_jsx_data = data
        end

        def ruby_jsx_dispatch(handler, event)
          case handler
      #{calls}
          end
        end

        def ruby_jsx_html
          render(#{props}).markup
        end

        def ruby_jsx_unmount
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

  def element
    expect(/</)
    name = expect(/[A-Za-z][\w-]*/)
    component = name.match?(/\A[A-Z]/)
    attributes = []
    until @input.check(%r{\s*/?>})
      expect(/\s+/)
      key = expect(/[A-Za-z_][\w:-]*/)
      expect(/\s*=\s*/)
      value = @input.scan(/"[^"]*"/)
      value = value ? value[1...-1].dump : expression
      error("duplicate attribute #{key}") if attributes.any? { |attr, _| attr == key }
      attributes << [key, value]
    end

    closed = expect(%r{\s*/?>}).end_with?("/>")
    if component
      error("components must be self-closing") unless closed
      args = attributes.map do |key, value|
        error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/)
        "#{key}: #{value}"
      end
      return "#{name}.render(#{args.join(', ')})"
    end

    opening = [("<" + name).dump]
    attributes.each do |key, value|
      if @client && key.start_with?("on_")
        handler = value[/\A\(\s*:([a-z_][a-z0-9_]*)\s*\)\z/, 1]
        error("#{key} expects a method symbol") unless handler

        @handlers << handler
        type = key.delete_prefix("on_").tr("_", "-")
        error("invalid event name #{key}") unless type.match?(/\A[a-z][a-z0-9-]*\z/)
        if type == "response" && name != "form"
          error("on_response can only be used on a form")
        end
        @events << (type == "response" ? "submit" : type)
        key = "data-ruby-on-#{type}"
        value = handler.dump
      end
      opening << "HTML.attribute(#{key.dump}, #{value})"
    end
    opening << '">"'
    pieces = opening
    unless VOID.include?(name)
      pieces.concat(children(name)) unless closed
      pieces << ("</" + name + ">").dump
    end

    "HTML::Fragment.new(#{pieces.join(' + ')})"
  end

  def children(name)
    pieces = []
    until @input.scan(%r{</#{Regexp.escape(name)}\s*>})
      if @input.check(/<[A-Za-z]/)
        pieces << "HTML.child(#{element})"
      elsif @input.check(/\{/)
        pieces << "HTML.child(#{expression})"
      elsif (literal = @input.scan(/[^<{]+/))
        text = literal.gsub(/\s+/, " ")
        pieces << "HTML.escape(#{text.dump})" unless text.strip.empty? && literal.include?("\n")
      else
        error("expected content or </#{name}>")
      end
    end
    pieces
  end

  def expression
    expect(/\{/)
    start = @input.pos
    depth = 1
    Prism.lex("{" + @input.rest).value.drop(1).each do |token, _state|
      depth += 1 if %i[BRACE_LEFT LAMBDA_BEGIN].include?(token.type)
      next unless token.type == :BRACE_RIGHT

      depth -= 1
      next unless depth.zero?

      finish = start + token.location.start_offset - 1
      @input.pos = finish + 1
      return "(" + @source.byteslice(start...finish) + ")"
    end
    error("missing } in Ruby expression")
  end

  def expect(pattern)
    @input.scan(pattern) || error("expected #{pattern.inspect}")
  end

  def line
    @source.byteslice(0, @input.pos).count("\n") + 1
  end

  def error(message)
    raise "#{@path}:#{line}: #{message}"
  end
end
