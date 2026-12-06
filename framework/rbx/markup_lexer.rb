# frozen_string_literal: true

require 'ripper'

class RBX
  # Uses Ripper to distinguish RBX opening tags from Ruby operators.
  class MarkupLexer < Ripper
    def initialize(source, &input)
      @lines = Enumerator.new do |lines|
        @writer = lines
        input.call(self)
      end
      # Pick a short identifier absent from the input, including heredoc delimiters.
      taken = source.scan(/facetmarkupprobe[0-9]+z/).to_h { |token| [token, true] }
      suffix = 0
      suffix += 1 while taken.key?("facetmarkupprobe#{suffix}z")
      @probe = "facetmarkupprobe#{suffix}z"
      super(self)
    end

    def gets
      @lines.next
    rescue StopIteration
      nil
    end

    def markup?
      @in_code = false
      @writer << "#{@probe}\n"
      @in_code
    end

    def source(line)
      @writer << line
    end

    def markup(markup)
      # Continue the probe expression so Ripper sees locals introduced by it.
      ".itself(#{markup})\n".each_line { |line| @writer << line }
    end

    def on_ident(token)
      @in_code = true if token == @probe
    end
  end
  private_constant :MarkupLexer
end
