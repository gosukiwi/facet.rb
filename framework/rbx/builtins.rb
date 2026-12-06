require_relative "builtins/link"
require_relative "builtins/metadata"
require_relative "builtins/javascript_import_map"

class RBX
  module Builtins
    include Link
    include Metadata
    include JavaScriptImportMap

    REGISTRY = {
      "Link" => :builtin_link,
      "Metadata" => :builtin_metadata,
      "JavaScriptImportMap" => :builtin_javascript_import_map
    }.freeze
    private_constant :REGISTRY

    private

    def builtin_handler(name)
      REGISTRY[name]
    end

    def prepare_builtin(name)
      return unless name == "Link"

      opening_line = line
      padding = "\n" * (opening_line - @markup_line)
      @markup_line = opening_line
      [opening_line, padding]
    end

    def validate_builtin_links
      return unless @route_paths

      @builtin_links.each do |attributes, opening_line|
        values = attributes.to_h { |key, value, _| [key, value] }
        parse_value = ->(value) { value && Prism.parse(value).value.statements.body.first }
        @route_paths.validate_link(parse_value.call(values["to"]), parse_value.call(values["params"]), @path, opening_line)
      end
    end
  end
end
