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
      markup = root_markup(output.bytesize, roots)
      markup = strip_builtin_markers(markup, output.bytesize) if @route_paths
      output << markup
      output << "\n" * (line - start_line - markup.count("\n"))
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
      expect(/</)
      return render_local_component(preserve_whitespace) if @input.scan(/\./)

      name = expect(/[A-Za-z][\w-]*/)
      named_element(name, preserve_whitespace)
    ensure
      @element_depth -= 1
    end

    def named_element(name, preserve_whitespace)
      builtin = builtin_handler(name)
      context = send(builtin.last) if builtin&.last
      tag = read_tag(name)
      if builtin
        reject_attribute_spread!(tag, "#{name} does not support attribute spreads")
        return send(builtin.first, tag.attributes, tag.closed, context, preserve_whitespace)
      end

      return render_component(tag, preserve_whitespace) if component_tag?(name)

      render_html(tag, preserve_whitespace)
    end

    def read_tag(name)
      script = script_tag?(name)
      tag_line = line if (script && !@client) || (@mail && component_tag?(name))
      error('literal script is not allowed in mail views') if script && @mail == :template
      attributes = read_attributes(name)
      closed = expect(%r{\s*/?>}).end_with?('/>')
      Tag.new(name, tag_line, attributes, closed)
    end

    def component_tag?(name)
      name.match?(/\A[A-Z]/)
    end

    def spread_attributes?(tag)
      tag.attributes.any? { |entry| spread_entry?(entry) }
    end

    def ascii_downcase(text)
      text.tr('A-Z', 'a-z')
    end

    def read_attribute_value(name)
      quoted = @input.scan(/"[^"]*"/)
      literal = quoted&.slice(1...-1)
      [name, literal ? literal.dump : expression, literal]
    end

    def bare_html_attribute?(tag_name, name)
      !component_tag?(tag_name) && HTML::BOOLEAN_ATTRIBUTES.include?(ascii_downcase(name))
    end

    def script_tag?(name)
      !component_tag?(name) && name.casecmp?('script')
    end
  end
  private_constant :Markup
end
