# frozen_string_literal: true

class RBX
  # Emits HTML fragment expressions and preserves their template line information.
  module HTMLMarkup
    private

    def render_html(tag, preserve_whitespace)
      pieces = html_opening(tag)
      unless Markup::VOID.include?(tag.name)
        pieces.concat(html_children(tag, preserve_whitespace)) unless tag.closed
        pieces << "</#{tag.name}>".dump
      end
      fragment(tag, pieces)
    end

    def html_children(tag, preserve_whitespace)
      if Markup::RAW_TEXT.include?(tag.name)
        expect(%r{(.*?)</#{Regexp.escape(tag.name)}\s*>}m)
        [@input[1].dump]
      else
        children(tag.name, preserve_whitespace || tag.name == 'pre')
      end
    end

    def fragment(tag, pieces)
      return "HTML::Fragment.new(#{pieces.join(' + ')})" unless captures_child_data?

      if !@client && script_tag?(tag.name)
        diagnostic = "#{@path}:#{tag.line}: literal script is not allowed in mail views"
      end
      "HTML.fragment([#{pieces.join(', ')}], #{diagnostic ? diagnostic.dump : 'nil'})"
    end

    def children(name, preserve_whitespace)
      pieces = []
      until @input.scan(%r{</#{Regexp.escape(name)}\s*>})
        piece = child_piece(name, preserve_whitespace)
        pieces << piece if piece
      end
      pieces
    end

    def child_piece(name, preserve_whitespace)
      if @input.check(/<(?:[A-Za-z]|\.)/)
        wrap_child(element(preserve_whitespace: preserve_whitespace))
      elsif @input.check(/\{/)
        wrap_child(expression)
      elsif (literal = @input.scan(/[^<{]+/))
        literal_child(literal, preserve_whitespace)
      else
        error("expected content or </#{name}>")
      end
    end

    def wrap_child(child)
      wrapper = captures_child_data? ? 'HTML::Child.new' : 'HTML.child'
      "#{wrapper}(#{child})"
    end

    def literal_child(literal, preserve_whitespace)
      text = preserve_whitespace ? literal : literal.gsub(/\s+/, ' ')
      HTML.escape(text).dump if preserve_whitespace || !text.strip.empty? || !literal.include?("\n")
    end

    def captures_child_data?
      @client || @mail != :template
    end
  end
  private_constant :HTMLMarkup
end
