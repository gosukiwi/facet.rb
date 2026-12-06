require "strscan"

# Mail styles are named declaration blocks, not a cascade or a stylesheet asset.
class MailStylesheet
  def initialize(path)
    @path = path
    @input = StringScanner.new(File.read(path))
  end

  def exports
    result = {}
    until @input.eos?
      whitespace
      break if @input.eos?
      line = current_line
      selector = read_until("{").strip
      fail_at(line, "expected a simple class selector") unless selector.match?(/\A\.[a-z_][a-zA-Z0-9_]*\z/)
      name = selector.delete_prefix(".")
      fail_at(line, "duplicate mail style #{name.inspect}") if result.key?(name)
      fail_at(line, "expected a declaration block") unless @input.scan(/\{/)
      declarations = read_until("}").strip
      fail_at(line, "expected the end of the declaration block") unless @input.scan(/\}/)
      result[name] = declarations
    end
    result
  end

  private

  def whitespace
    loop do
      @input.skip(/\s+/)
      break unless @input.scan(%r{/\*.*?\*/}m)
    end
  end

  def read_until(terminator)
    result = +""
    until @input.eos? || @input.check(Regexp.new(Regexp.escape(terminator)))
      line = current_line
      token = @input.scan(%r{/\*.*?\*/}m) || @input.scan(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/m) || @input.scan(/\\./m)
      if token
        result << (token.start_with?("/*") ? " " : token)
      else
        char = @input.getch
        if char == "{" || char == "}" || (char == "@" && (terminator == "{" || result.rstrip.end_with?(";") || result.strip.empty?))
          fail_at(line, "at-rules and nested blocks are not allowed in mail styles")
        end
        result << char
      end
    end
    result
  end

  def current_line
    1 + @input.string.byteslice(0, @input.pos).count("\n")
  end

  def fail_at(line, message)
    raise "#{@path}:#{line}: #{message}"
  end
end
