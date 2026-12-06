# frozen_string_literal: true

class RBX
  # Uses Prism tokens to locate the closing brace of a Ruby interpolation.
  module Expression
    private

    def expression
      expect(/\{/)
      start_line = line
      start = @input.pos
      finish = expression_end(start)
      @input.pos = finish + 1
      # Match the source location of Ruby expressions after lowering markup.
      padding = "\n" * (start_line - @markup_line)
      @markup_line = line
      "(#{padding}#{@source.byteslice(start...finish)})"
    end

    def expression_end(start)
      # Ask Prism for just enough Ruby to find the matching brace. Grow the
      # window for long expressions, keeping short interpolations local.
      available = @source.bytesize - start
      length = [128, available].min
      loop do
        token = closing_brace(@source.byteslice(start, length))
        return start + token.location.start_offset - 1 if token
        break if length == available

        length = [length * 2, available].min
      end
      error('missing } in Ruby expression')
    end

    def closing_brace(snippet)
      depth = 1
      Prism.lex("{#{snippet}").value.drop(1).find do |entry|
        token = entry.first
        depth += 1 if %i[BRACE_LEFT LAMBDA_BEGIN].include?(token.type)
        next false unless token.type == :BRACE_RIGHT

        depth -= 1
        depth.zero?
      end&.first
    end
  end
  private_constant :Expression
end
