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
  end

  def compile
    output = +""
    until @input.eos?
      if (prefix = @input.scan(/[ \t]*(?:return[ \t]+)?(?=<[A-Za-z])/))
        start_line = line
        markup = element
        output << prefix << markup
        output << "\n" * (line - start_line - markup.count("\n"))
        tail = @input.scan(/[ \t]*(?:#[^\n]*)?(?:\n|\z)/)
        error("expected end of line after markup") unless tail
        output << tail
      else
        output << @input.scan(/[^\n]*\n|[^\n]+\z/)
      end
    end
    parsed = Prism.parse(output)
    unless parsed.success?
      diagnostic = parsed.errors.first
      raise "#{@path}:#{diagnostic.location.start_line}: #{diagnostic.message}"
    end
    output
  end

  private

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
