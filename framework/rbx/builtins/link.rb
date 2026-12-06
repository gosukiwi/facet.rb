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

      def builtin_link(attributes, closed, context, preserve_whitespace)
        link_line, link_padding = context
        raise "#{@path}:#{link_line}: Link requires a server web view" if @client || @mail
        raise "#{@path}:#{link_line}: Link must have children and a closing tag" if closed
        raise "#{@path}:#{link_line}: Link requires to" unless attributes.any? { |key, _, _| key == 'to' }

        attributes.each { |key, _, _| raise "#{@path}:#{link_line}: Link owns href" if key.downcase == 'href' }
        error('js_adapter requires a client component HTML container') if attributes.any? do |key, _, _|
          key == 'js_adapter'
        end
        marker = builtin_link_marker(link_line)

        entries = attributes.map do |key, value, _literal|
          value = "HTML.attribute(#{key.dump}, #{value})" unless %w[to params query].include?(key)
          "#{key.dump} => #{value}"
        end
        opening = "::HTML.link_open({#{entries.join(', ')}})"
        opening = "#{marker}#{opening}" if marker
        pieces = [opening]
        pieces.concat(children('Link', preserve_whitespace))
        pieces << '</a>'.dump
        "#{link_padding}HTML.fragment([#{pieces.join(', ')}], nil)"
      end
    end
  end
end
