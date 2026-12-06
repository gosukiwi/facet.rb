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

      line = current_line
      selector = @input.scan(/\.[a-zA-Z_][a-zA-Z0-9_]*/)
      fail_at(line, 'expected a simple class selector') unless selector
      whitespace
      fail_at(line, 'expected a simple class selector followed by a declaration block') unless @input.scan(/\{/)
      name = selector.delete_prefix('.')
      fail_at(line, "duplicate mail style #{name.inspect}") if result.key?(name)
      declarations = read_declarations.strip
      fail_at(line, 'expected the end of the declaration block') unless @input.scan(/\}/)
      result[name] = declarations
    end
    result
  end

  private

  def whitespace
    loop do
      advance(@input.scan(/\s+/))
      comment = @input.scan(%r{/\*.*?\*/}m)
      break unless comment

      advance(comment)
    end
  end

  def read_declarations
    result = +''
    depth = 0
    declaration_start = true
    until @input.eos? || (depth.zero? && @input.check(/\}/))
      line = current_line
      url = unless result[-1]&.match?(/[a-zA-Z0-9_-]/)
              @input.scan(/url\((?:\\.|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\\)'"(])*\)/im)
            end
      token = url || @input.scan(%r{/\*.*?\*/}m) || @input.scan(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/m) || @input.scan(/\\./m)
      if token
        advance(token)
        result << token
        declaration_start = false unless token.start_with?('/*')
      else
        char = @input.getch
        advance(char)
        if depth.zero? && (char == '{' || char == '}' || (char == '@' && declaration_start))
          fail_at(line, 'at-rules and nested blocks are not allowed in mail styles')
        end
        depth += 1 if char == '('
        depth -= 1 if char == ')' && depth.positive?
        declaration_start = true if depth.zero? && char == ';'
        declaration_start = false unless char.match?(/\s/) || (depth.zero? && char == ';')
        result << char
      end
    end
    result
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
