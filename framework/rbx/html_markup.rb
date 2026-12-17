# frozen_string_literal: true

class RBX
  # Emits HTML fragment expressions and preserves their template line information.
  module HTMLMarkup
    private

    def render_html(tag, preserve_whitespace)
      opening = html_opening(tag)
      contents = html_contents(tag, preserve_whitespace)
      key = tag.attributes.find { |name,| name.casecmp?('key') }
      key ? render_keyed_html(tag, key, opening, contents) : render_plain_html(tag, opening, contents)
    end

    def render_plain_html(tag, opening, contents)
      record_root_opening(opening, 'HTML.fragment(['.bytesize)
      fragment(tag, opening + contents)
    end

    def render_keyed_html(tag, key, opening, contents)
      prefix = keyed_html_prefix(tag, key)
      record_root_opening(opening, prefix.bytesize)
      "#{prefix}#{opening.join(', ')}] + [#{contents.join(', ')}] }"
    end

    def html_contents(tag, preserve_whitespace)
      return [] if Markup::VOID.include?(tag.name)

      contents = []
      contents.concat(html_children(tag, preserve_whitespace)) unless tag.closed
      contents << "</#{tag.name}>".dump
      contents
    end

    def keyed_html_prefix(tag, key)
      diagnostic = script_diagnostic(tag)
      call_site = "#{@path}:t#{tag.offset}"
      development = @development ? 'true' : 'false'
      "HTML.scoped_html_element(#{tag.name.dump}, " \
        "HTML.normalize_rbx_key(#{tag.name.dump}, #{key[1]}), " \
        "#{call_site.dump}, #{development}, #{diagnostic ? diagnostic.dump : 'nil'}) { ["
    end

    def record_root_opening(opening, base_bytesize)
      return unless @element_depth == 1

      @root_opening = base_bytesize + opening.first.bytesize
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
      diagnostic = script_diagnostic(tag)
      development = @development ? ', development: true' : ''
      "HTML.fragment([#{pieces.join(', ')}], #{diagnostic ? diagnostic.dump : 'nil'}#{development})"
    end

    def script_diagnostic(tag)
      return unless !@client && script_tag?(tag.name)

      "#{@path}:#{tag.line}: literal script is not allowed in mail views"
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
