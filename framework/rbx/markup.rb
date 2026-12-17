# frozen_string_literal: true

class RBX
  # Reads markup in the Ruby stream while keeping diagnostics on the original source lines.
  module Markup
    Tag = Data.define(:name, :line, :attributes, :closed, :offset)
    VOID = %w[area base br col embed hr img input link meta param source track wbr].freeze
    RAW_TEXT = %w[script style].freeze

    private

    def lower_markup
      output = +''
      roots = {}
      @markup_lines = []
      @local_component_methods = []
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
      markup = root_markup(output.bytesize, roots)
      end_line = line
      @markup_lines.concat((start_line..end_line).to_a)
      markup = strip_builtin_markers(markup, output.bytesize) if @route_paths
      output << markup
      output << "\n" * (end_line - start_line - markup.count("\n"))
      output << markup_tail
      markup
    end

    def root_markup(start, roots)
      tag = @input.check(/<\.?[A-Za-z][\w-]*/)
      @root_opening = nil
      @element_depth = 0
      markup = element
      roots[start] = [tag, @root_opening && start + @root_opening]
      markup
    end

    def markup_tail
      @input.scan(/[ \t]*(?:#[^\n]*)?(?:\n|\z)/) || error('expected end of line after markup')
    end

    def element(preserve_whitespace: false)
      @element_depth += 1
      offset = @input.pos
      expect(/</)
      return render_local_component(preserve_whitespace, offset) if @input.scan(/\./)

      name = expect(/[A-Za-z][\w-]*/)
      named_element(name, preserve_whitespace, offset)
    ensure
      @element_depth -= 1
    end

    def named_element(name, preserve_whitespace, offset)
      builtin = builtin_handler(name)
      context = send(builtin.last) if builtin&.last
      tag = read_tag(name, offset)
      return render_builtin(builtin, tag, context, preserve_whitespace) if builtin
      return render_component(tag, preserve_whitespace) if component_tag?(name)

      render_html(tag, preserve_whitespace)
    end

    def read_tag(name, offset)
      script = script_tag?(name)
      tag_line = line
      error('literal script is not allowed in mail views') if script && @mail == :template
      attributes = read_attributes
      closed = expect(%r{\s*/?>}).end_with?('/>')
      Tag.new(name, tag_line, attributes, closed, offset)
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
      error('data-ruby-key is reserved') if name.casecmp?('data-ruby-key')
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
  end
  private_constant :Markup
end
