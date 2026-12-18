# frozen_string_literal: true

require_relative 'builtins/link'
require_relative 'portal'
require_relative 'builtins/metadata'
require_relative 'builtins/javascript_import_map'
require_relative 'builtins/facet_runtime'

class RBX
  # Registers the markup tags handled directly by the RBX compiler.
  module Builtins
    include Link
    include Portal
    include Metadata
    include JavaScriptImportMap
    include FacetRuntime

    REGISTRY = {
      'Link' => %i[builtin_link prepare_link],
      'Portal' => [:builtin_portal, nil],
      'Metadata' => [:builtin_metadata, nil],
      'JavaScriptImportMap' => [:builtin_javascript_import_map, nil],
      'FacetRuntime' => %i[builtin_facet_runtime prepare_facet_runtime]
    }.freeze
    private_constant :REGISTRY

    private

    def builtin_handler(name)
      REGISTRY[name]
    end

    def render_builtin(builtin, tag, context, preserve_whitespace)
      send(builtin.first, tag, context, preserve_whitespace)
    end

    def reject_builtin_key(tag)
      return unless tag.attributes.any? { |entry| reserved_key_attribute?(entry.first) }

      raise "#{@path}:#{tag.line}: #{tag.name} does not accept key"
    end

    def reserved_key_attribute?(name)
      name.casecmp?('key') || name.casecmp?('data-ruby-key')
    end

    def builtin_link_marker(opening_line)
      return unless @route_paths

      @builtin_marker_prefix ||= choose_marker_prefix
      marker = "#{@builtin_marker_prefix}#{@builtin_links.length}__"
      @builtin_links[marker] = opening_line
      marker
    end

    def choose_marker_prefix
      index = 0
      loop do
        prefix = "\0facet_rbx_link_#{index}_"
        break prefix unless @source.include?(prefix)

        index += 1
      end
    end

    def strip_builtin_markers(markup, root_offset)
      return markup unless @builtin_marker_prefix && markup.include?(@builtin_marker_prefix)

      removed = 0
      pattern = /#{Regexp.escape(@builtin_marker_prefix)}[0-9]+__/n
      stripped = markup.b.gsub(pattern) do |marker|
        @builtin_link_locations[root_offset + Regexp.last_match.begin(0) - removed] = @builtin_links.fetch(marker)
        removed += marker.bytesize
        ''
      end
      stripped.force_encoding(markup.encoding)
    end
  end
end
