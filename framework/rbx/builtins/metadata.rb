class RBX
  module Builtins
    module Metadata
      private

      def builtin_metadata(attributes, closed, _context, _preserve_whitespace)
        error('components must be self-closing') unless closed
        attributes.each { |key, _| error("invalid component prop #{key}") unless key.match?(/\A[a-z_]\w*\z/) }
        error('Metadata requires a server view') if @client || @mail
        entries = attributes.map { |key, value| "#{key.dump} => #{value}" }
        return 'HTML::Fragment.new("")' if entries.empty?

        "HTML::Fragment.new(\"\", nil, {#{entries.join(', ')}})"
      end
    end
  end
end
