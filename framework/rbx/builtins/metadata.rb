# frozen_string_literal: true

class RBX
  module Builtins
    # Produces page metadata for the enclosing layout without markup.
    module Metadata
      private

      def builtin_metadata(tag, _context, _preserve_whitespace)
        reject_builtin_key(tag)
        error('components must be self-closing') unless tag.closed
        entries = tag.attributes.map do |key, value|
          error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/)
          "#{key.dump} => #{value}"
        end
        error('Metadata requires a server view') if @client || @mail
        return 'HTML::Fragment.new("")' if entries.empty?

        "HTML::Fragment.new(\"\", nil, {#{entries.join(', ')}})"
      end
    end
  end
end
