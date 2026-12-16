# frozen_string_literal: true

class RBX
  module Builtins
    # Produces page metadata for the enclosing layout without markup.
    module Metadata
      private

      def builtin_metadata(attributes, closed, _context, _preserve_whitespace)
        error('components must be self-closing') unless closed
        entries = attributes.map do |key, value|
          error("invalid component prop #{key}") unless HTML.valid_component_prop_name?(key)
          "#{key.dump} => #{value}"
        end
        error('Metadata requires a server view') if @client || @mail
        return 'HTML::Fragment.new("")' if entries.empty?

        "HTML::Fragment.new(\"\", nil, {#{entries.join(', ')}})"
      end
    end
  end
end
