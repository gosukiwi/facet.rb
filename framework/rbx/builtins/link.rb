# frozen_string_literal: true

class RBX
  module Builtins
    # Compiles links and records their source locations for route validation.
    module Link
      private

      def prepare_link
        opening_line = line
        padding = "\n" * (opening_line - @markup_line)
        @markup_line = opening_line
        [opening_line, padding]
      end

      def builtin_link(tag, context, preserve_whitespace)
        reject_builtin_key(tag)
        link_line, link_padding = context
        validate_link_tag(tag.attributes.map(&:first), tag.closed, link_line)
        marker = builtin_link_marker(link_line)

        entries = link_attributes(tag.attributes)
        opening = "::HTML.link_open({#{entries.join(', ')}})"
        opening = "#{marker}#{opening}" if marker
        pieces = [opening, *children('Link', preserve_whitespace), '</a>'.dump]
        development = @development ? ', development: true' : ''
        "#{link_padding}HTML.fragment([#{pieces.join(', ')}], nil#{development})"
      end

      def validate_link_tag(names, closed, line)
        raise "#{@path}:#{line}: Link requires a server web view" if @client || @mail
        raise "#{@path}:#{line}: Link must have children and a closing tag" if closed
        raise "#{@path}:#{line}: Link requires to" unless names.include?('to')

        validate_link_attributes(names, line)
      end

      def validate_link_attributes(names, line)
        raise "#{@path}:#{line}: Link owns href" if names.any? { |name| name.downcase == 'href' }

        error('js_adapter requires a client component HTML container') if names.include?('js_adapter')
      end

      def link_attributes(attributes)
        attributes.map do |key, value, _literal|
          value = "HTML.attribute(#{key.dump}, #{value})" unless %w[to params query].include?(key)
          "#{key.dump} => #{value}"
        end
      end
    end
  end
end
