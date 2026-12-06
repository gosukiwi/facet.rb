# frozen_string_literal: true

require 'strscan'

# Mail styles are named declaration blocks, not a cascade or a stylesheet asset.
class MailStylesheet
  def initialize(path)
    @path = path
    @input = StringScanner.new(File.read(path))
    @line = 1
  end

  def exports
    result = {}
    until @input.eos?
      whitespace
      break if @input.eos?

      name, declarations = read_block(result)
      result[name] = declarations
    end
    result
  end

  private

  def read_block(result)
    line = current_line
    selector = @input.scan(/\.[a-zA-Z_][a-zA-Z0-9_]*/)
    fail_at(line, 'expected a simple class selector') unless selector
    whitespace
    fail_at(line, 'expected a simple class selector followed by a declaration block') unless @input.scan(/\{/)
    name = selector.delete_prefix('.')
    fail_at(line, "duplicate mail style #{name.inspect}") if result.key?(name)
    declarations = read_declarations.strip
    fail_at(line, 'expected the end of the declaration block') unless @input.scan(/\}/)
    [name, declarations]
  end

  def whitespace
    loop do
      advance(@input.scan(/\s+/))
      comment = @input.scan(%r{/\*.*?\*/}m)
      break unless comment

      advance(comment)
    end
  end

  def read_declarations
    @result = +''
    @depth = 0
    @declaration_start = true
    until @input.eos? || (@depth.zero? && @input.check(/\}/))
      token = read_token
      token ? append_token(token) : append_character
    end
    @result
  end

  def read_token
    url = unless @result[-1]&.match?(/[a-zA-Z0-9_-]/)
            @input.scan(/url\((?:\\.|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\\)"'(])*\)/im)
          end
    url || @input.scan(%r{/\*.*?\*/}m) || @input.scan(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/m) || @input.scan(/\\./m)
  end

  def append_token(token)
    advance(token)
    @result << token
    @declaration_start = false unless token.start_with?('/*')
  end

  def append_character
    line = current_line
    char = @input.getch
    advance(char)
    fail_at(line, 'at-rules and nested blocks are not allowed in mail styles') if forbidden_character?(char)
    @depth += 1 if char == '('
    @depth -= 1 if char == ')' && @depth.positive?
    return @result << char if char.match?(/\s/)

    @declaration_start = @depth.zero? && char == ';'
    @result << char
  end

  def forbidden_character?(char)
    @depth.zero? && (char == '{' || char == '}' || (char == '@' && @declaration_start))
  end

  def advance(token)
    @line += token.count("\n") if token
  end

  def current_line
    @line
  end

  def fail_at(line, message)
    raise "#{@path}:#{line}: #{message}"
  end
end
