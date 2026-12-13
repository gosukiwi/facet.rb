# frozen_string_literal: true

class RBX
  # Reads markup in the Ruby stream while keeping diagnostics on the original source lines.
  module Markup
    Tag = Data.define(:name, :line, :attributes, :closed)
    VOID = %w[area base br col embed hr img input link meta param source track wbr].freeze
    RAW_TEXT = %w[script style].freeze

    private

    def lower_markup
      output = +''
      roots = {}
      lexer = MarkupLexer.new(@source) do |stream|
        lower_line(stream, output, roots) until @input.eos?
      end
      lexer.parse
      output << @input.rest # Ripper stops reading at __END__.
      [output, roots]
    end

    def lower_line(stream, output, roots)
      prefix = @input.check(/[ \t]*(?:return[ \t]+)?(?=<(?:[A-Za-z]|\.))/)
      if prefix && stream.markup?
        @input.pos += prefix.bytesize
        output << prefix
        stream.markup(markup_line(output, roots))
      else
        source_line = @input.scan(/[^\n]*\n|[^\n]+\z/)
        output << source_line
        stream.source(source_line)
      end
    end

    def markup_line(output, roots)
      @markup_line = start_line = line
      roots[output.bytesize] = @input.check(/<\.?[A-Za-z][\w-]*/)
      markup = element
      markup = strip_builtin_markers(markup, output.bytesize) if @route_paths
      output << markup
      output << "\n" * (line - start_line - markup.count("\n"))
      output << markup_tail
      markup
    end

    def markup_tail
      @input.scan(/[ \t]*(?:#[^\n]*)?(?:\n|\z)/) || error('expected end of line after markup')
    end

    def element(preserve_whitespace: false)
      expect(/</)
      return render_local_component if @input.scan(/\./)

      name = expect(/[A-Za-z][\w-]*/)
      builtin = builtin_handler(name)
      context = send(builtin.last) if builtin&.last
      tag = read_tag(name)
      return send(builtin.first, tag.attributes, tag.closed, context, preserve_whitespace) if builtin

      render_element(tag, preserve_whitespace)
    end

    def read_tag(name)
      script = script_tag?(name)
      tag_line = line if (script && !@client) || (@mail && component_tag?(name))
      error('literal script is not allowed in mail views') if script && @mail == :template
      attributes = read_attributes
      closed = expect(%r{\s*/?>}).end_with?('/>')
      Tag.new(name, tag_line, attributes, closed)
    end

    def read_attributes
      attributes = []
      until @input.check(%r{\s*/?>})
        name, value, literal = read_attribute
        error("duplicate attribute #{name}") if attributes.any? { |attribute| attribute.first == name }
        attributes << [name, value, literal]
      end
      attributes
    end

    def read_attribute
      expect(/\s+/)
      name = expect(/[A-Za-z_][\w:-]*/)
      expect(/\s*=\s*/)
      quoted = @input.scan(/"[^"]*"/)
      literal = quoted&.slice(1...-1)
      [name, literal ? literal.dump : expression, literal]
    end

    def component_tag?(name)
      name.match?(/\A[A-Z]/)
    end

    def script_tag?(name)
      !component_tag?(name) && name.casecmp?('script')
    end

    def render_component(tag)
      error('components must be self-closing') unless tag.closed

      args = component_arguments(tag)
      render = "#{tag.name}.render(#{args.join(', ')})"
      @mail ? mail_component(tag, render) : render
    end

    def component_arguments(tag)
      tag.attributes.map do |key, value|
        error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/)
        "#{key}: #{value}"
      end
    end

    def mail_component(tag, render)
      diagnostic = "#{@path}:#{tag.line}: client component <#{tag.name}> is not allowed in mail views"
      "(if #{tag.name}.respond_to?(:facet_client_component?) && ::Fiber[:facet_mail_render] " \
        "then raise #{diagnostic.dump} else HTML.mail_child(#{render}) end)"
    end
  end
  private_constant :Markup
end
