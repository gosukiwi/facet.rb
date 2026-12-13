# frozen_string_literal: true

class RBX
  module Builtins
    # Emits the browser runtime only when the app has compiled client components.
    module FacetRuntime
      private

      def prepare_facet_runtime
        "#{@path}:#{line}: FacetRuntime is not allowed in mail views"
      end

      def builtin_facet_runtime(attributes, closed, diagnostic, _preserve_whitespace)
        error('FacetRuntime is not allowed in mail views') if @mail
        error('FacetRuntime requires a server view') if @client
        error('FacetRuntime must be self-closing with no props') unless closed && attributes.empty?
        markup = %q{defined?(Facet::BROWSER_RUNTIME_ENABLED) && Facet::BROWSER_RUNTIME_ENABLED ? "<script type=\"module\" src=\"#{Facet.asset_path('facet.js')}\"></script>" : ''}
        "HTML::Fragment.new(#{markup}, #{diagnostic.dump})"
      end
    end
  end
end
