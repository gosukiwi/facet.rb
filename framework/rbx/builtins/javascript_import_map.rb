# frozen_string_literal: true

class RBX
  module Builtins
    # Emits the app import map as a self-closing server component.
    module JavaScriptImportMap
      private

      def builtin_javascript_import_map(attributes, closed, _context, _preserve_whitespace)
        error('JavaScriptImportMap is not allowed in mail views') if @mail
        error('JavaScriptImportMap requires a server view') if @client
        error('JavaScriptImportMap must be self-closing with no props') unless closed && attributes.empty?
        "HTML::Fragment.new(#{@javascript_import_map.dump})"
      end
    end
  end
end
