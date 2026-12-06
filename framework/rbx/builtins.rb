require_relative "builtins/link"
require_relative "builtins/metadata"
require_relative "builtins/javascript_import_map"

class RBX
  module Builtins
    include Link
    include Metadata
    include JavaScriptImportMap

    REGISTRY = {
      "Link" => [:builtin_link, :prepare_link],
      "Metadata" => [:builtin_metadata, nil],
      "JavaScriptImportMap" => [:builtin_javascript_import_map, nil]
    }.freeze
    private_constant :REGISTRY

    private

    def builtin_handler(name)
      REGISTRY[name]
    end

    def builtin_link_marker(opening_line)
      return unless @route_paths

      unless @builtin_marker_prefix
        index = 0
        begin
          @builtin_marker_prefix = "\0facet_rbx_link_#{index}_"
          index += 1
        end while @source.include?(@builtin_marker_prefix)
      end
      marker = "#{@builtin_marker_prefix}#{@builtin_links.length}__"
      @builtin_links[marker] = opening_line
      marker
    end

    def strip_builtin_markers(markup, root_offset)
      return markup unless @builtin_marker_prefix && markup.include?(@builtin_marker_prefix)

      removed = 0
      pattern = /#{Regexp.escape(@builtin_marker_prefix)}[0-9]+__/n
      stripped = markup.b.gsub(pattern) do |marker|
        @builtin_link_locations[root_offset + Regexp.last_match.begin(0) - removed] = @builtin_links.fetch(marker)
        removed += marker.bytesize
        ""
      end
      stripped.force_encoding(markup.encoding)
    end
  end
end
