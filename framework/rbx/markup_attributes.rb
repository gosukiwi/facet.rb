# frozen_string_literal: true

class RBX
  # Parses and validates markup attributes and HTML attribute spread entries.
  module MarkupAttributes
    Spread = Data.define(:expression, :line)
    COMMENT_TOKENS = %i[COMMENT EMBDOC_BEGIN EMBDOC_LINE EMBDOC_END].freeze

    private

    def read_attributes(tag_name)
      attributes = []
      seen = {}
      until @input.check(%r{\s*/?>})
        expect(/\s+/)
        append_attribute(attributes, seen, tag_name)
      end
      attributes
    end

    def append_attribute(attributes, seen, tag_name)
      if @input.check(/\{/)
        attributes << read_spread
      else
        read_explicit_attribute(attributes, seen, tag_name)
      end
    end

    def read_explicit_attribute(attributes, seen, tag_name)
      attribute_line = line
      name, value, literal = read_attribute(tag_name)
      key = component_tag?(tag_name) ? name : ascii_downcase(name)
      raise "#{@path}:#{attribute_line}: duplicate attribute #{name}" if seen.key?(key)

      seen[key] = true
      attributes << [name, value, literal]
    end

    def read_attribute(tag_name)
      name = expect(/[A-Za-z_][\w:-]*/)
      return read_attribute_value(name) if @input.scan(/\s*=\s*/)

      expect(/\s*=\s*/) unless bare_html_attribute?(tag_name, name)
      [name, 'true', nil]
    end

    def read_spread
      spread_line = line
      expect(/\{/)
      raw, finish = spread_body
      expression_start, expression_length = spread_expression_range(raw)
      source = raw.byteslice(expression_start, expression_length)
      padding = spread_padding(raw, expression_start, spread_line)
      @input.pos = finish + 1
      @markup_line = line
      Spread.new("(#{padding}#{source})", spread_line)
    end

    def spread_body
      start = @input.pos
      finish = expression_end(start)
      [@source.byteslice(start...finish), finish]
    end

    def spread_expression_range(raw)
      scanner = spread_prefix_scanner(raw)
      expression = spread_expression(scanner, raw)
      validate_spread_expression(expression)
      [scanner.pos, expression.bytesize]
    end

    def spread_prefix_scanner(raw)
      scanner = StringScanner.new(raw)
      scanner.scan(/[ \t\r\n]*/)
      error('attribute spread must start with **') unless scanner.scan(/\*\*/)
      scanner.scan(/[ \t\r\n]*/)
      scanner
    end

    def spread_expression(scanner, raw)
      body = raw.byteslice(scanner.pos, raw.bytesize - scanner.pos)
      trailing = body[/[ \t\r\n]*\z/]
      expression = body.byteslice(0, body.bytesize - trailing.bytesize)
      error('attribute spread requires a Ruby expression') if expression.empty?

      expression
    end

    def validate_spread_expression(expression)
      tokens = Prism.lex(expression).value
      if tokens.any? { |entry| COMMENT_TOKENS.include?(entry.first.type) }
        error('comments are not allowed in attribute spreads')
      end
      error('attribute spread must contain one Ruby expression') unless single_expression?(expression)
    end

    def single_expression?(expression)
      parsed = Prism.parse(expression)
      body = parsed.value.statements.body if parsed.success?
      return false unless body&.length == 1

      location = body.first.location
      location.start_offset.zero? && location.end_offset == expression.bytesize
    end

    def spread_padding(raw, expression_start, spread_line)
      expression_line = spread_line + raw.byteslice(0...expression_start).count("\n")
      "\n" * (expression_line - @markup_line)
    end

    def spread_entry?(entry)
      entry.is_a?(Spread)
    end

    def explicit_attributes(tag)
      tag.attributes.reject { |entry| spread_entry?(entry) }
    end

    def reject_attribute_spread!(tag, message)
      spread = tag.attributes.find { |entry| spread_entry?(entry) }
      raise "#{@path}:#{spread.line}: #{message}" if spread
    end
  end
  private_constant :MarkupAttributes
end
