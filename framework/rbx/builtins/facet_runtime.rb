# frozen_string_literal: true

class RBX
  module Builtins
    # Emits the browser runtime only when the app has compiled client components.
    module FacetRuntime
      private

      def builtin_facet_runtime(attributes, closed, _context, _preserve_whitespace)
        error('FacetRuntime is not allowed in mail views') if @mail
        error('FacetRuntime requires a server view') if @client
        error('FacetRuntime must be self-closing with no props') unless closed && attributes.empty?
        %q{HTML::Fragment.new(Facet::BROWSER_RUNTIME_ENABLED ? "<script type=\"module\" src=\"#{Facet.asset_path('facet.js')}\"></script>" : '')}
      end
    end
  end
end
