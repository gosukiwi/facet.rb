# frozen_string_literal: true

class RBX
  # Emits HTML fragment expressions and preserves their template line information.
  module HTMLMarkup
    private

    def render_html(tag, preserve_whitespace)
      pieces = html_opening(tag)
      append_html_children(tag, pieces, preserve_whitespace)
      result = fragment(tag, pieces)
      key = tag.attributes.find { |name,| name.casecmp?('key') }
      prefix = keyed_prefix(tag, key)
      result = "#{prefix}#{result})" if prefix
      record_root_opening(pieces, prefix)
      result
    end

    def append_html_children(tag, pieces, preserve_whitespace)
      return if Markup::VOID.include?(tag.name)

      pieces.concat(html_children(tag, preserve_whitespace)) unless tag.closed
      pieces << "</#{tag.name}>".dump
    end

    def keyed_prefix(tag, key)
      return unless key

      development = @development ? 'true' : 'false'
      "HTML.keyed_element(HTML.normalize_rbx_key(#{tag.name.dump}, #{key[1]}), #{development}, "
    end

    def record_root_opening(pieces, prefix)
      return unless @element_depth == 1

      @root_opening = (prefix ? prefix.bytesize : 0) + 'HTML.fragment(['.bytesize + pieces.first.bytesize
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
      if !@client && script_tag?(tag.name)
        diagnostic = "#{@path}:#{tag.line}: literal script is not allowed in mail views"
      end
      development = @development ? ', development: true' : ''
      "HTML.fragment([#{pieces.join(', ')}], #{diagnostic ? diagnostic.dump : 'nil'}#{development})"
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
      "HTML::Child.new(#{child})"
    end

    def literal_child(literal, preserve_whitespace)
      text = preserve_whitespace ? literal : literal.gsub(/\s+/, ' ')
      HTML.escape(text).dump if preserve_whitespace || !text.strip.empty? || !literal.include?("\n")
    end
  end
  private_constant :HTMLMarkup
end
