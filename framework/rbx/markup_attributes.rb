# frozen_string_literal: true

class RBX
  # Parses and validates markup attributes and HTML attribute spread entries.
  module MarkupAttributes
    Spread = Data.define(:expression, :line)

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
      key = component_tag?(tag_name) ? name : HTML.ascii_downcase(name)
      error("duplicate attribute #{name}", attribute_line) if seen.key?(key)

      seen[key] = true
      attributes << [name, value, literal]
    end

    def read_attribute(tag_name)
      name = expect(HTML::ATTRIBUTE_NAME)
      return read_attribute_value(name) if @input.scan(/\s*=\s*/)

      expect(/\s*=\s*/) unless bare_html_attribute?(tag_name, name)
      [name, 'true', nil]
    end

    def read_attribute_value(name)
      literal = @input.scan(/"[^"]*"/)&.slice(1...-1)
      [name, literal ? literal.dump : expression, literal]
    end

    def bare_html_attribute?(tag_name, name)
      !component_tag?(tag_name) && HTML::BOOLEAN_ATTRIBUTES.include?(HTML.ascii_downcase(name))
    end

    def read_spread
      spread_line = line
      expect(/\{/)
      start = @input.pos
      finish = expression_end(start)
      raw = @source.byteslice(start...finish)
      expression_start, expression = spread_expression(raw)
      validate_spread_expression(expression)
      padding = spread_padding(raw, expression_start, spread_line)
      advance_spread(finish)
      Spread.new("(#{padding}#{expression})", spread_line)
    end

    def spread_expression(raw)
      prefix = /\A[ \t\r\n]*\*\*[ \t\r\n]*/.match(raw)
      error('attribute spread must start with **') unless prefix

      start = prefix.end(0)
      expression = raw.byteslice(start..).sub(/[ \t\r\n]*\z/, '')
      error('attribute spread requires a Ruby expression') if expression.empty?
      [start, expression]
    end

    def spread_padding(raw, expression_start, spread_line)
      "\n" * (spread_line + raw.byteslice(0, expression_start).count("\n") - @markup_line)
    end

    def advance_spread(finish)
      @input.pos = finish + 1
      @markup_line = line
    end

    def validate_spread_expression(expression)
      parsed = Prism.parse(expression)
      error('comments are not allowed in attribute spreads') unless parsed.comments.empty?
      error('attribute spread must contain one Ruby expression') unless single_expression?(parsed, expression)
    end

    def single_expression?(parsed, expression)
      body = parsed.value.statements.body if parsed.success?
      return false unless body&.length == 1

      location = body.first.location
      location.start_offset.zero? && location.end_offset == expression.bytesize
    end

    def attribute_chain(builder, tag)
      tag.attributes.reduce(builder) do |chain, entry|
        if spread_entry?(entry)
          "#{chain}.spread(#{entry.expression})"
        else
          key, argument = yield(entry)
          "#{chain}.set(#{key.dump}, #{argument})"
        end
      end
    end

    def spread_entry?(entry)
      entry.is_a?(Spread)
    end

    def spread_attributes?(tag)
      tag.attributes.any? { |entry| spread_entry?(entry) }
    end

    def explicit_attributes(tag)
      tag.attributes.reject { |entry| spread_entry?(entry) }
    end

    def reject_attribute_spread!(tag, message)
      spread = tag.attributes.find { |entry| spread_entry?(entry) }
      error(message, spread.line) if spread
    end
  end
  private_constant :MarkupAttributes
end
