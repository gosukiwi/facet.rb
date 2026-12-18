# frozen_string_literal: true

class RBX
  # Maps original-source offsets and Prism node locations to stable call-site strings.
  class SourcePositions
    def initialize(source, path)
      @path = path
      @line_starts = source.bytes.each_with_index.with_object([0]) do |(byte, index), offsets|
        offsets << index + 1 if byte == 10
      end
    end

    def call_site(offset)
      "#{@path}:#{offset}"
    end

    def node_call_site(node)
      location = node.location
      call_site((@line_starts[location.start_line - 1] || 0) + location.start_column)
    end
  end

  # Applies byte-offset replacements without changing the compiled source encoding.
  module SourceEdits
    private

    def apply_edits(output, edits)
      bytes = output.b
      edits.each_with_index
           .sort_by { |(offset, length, _replacement), index| [offset, length.zero? ? 0 : 1, index] }
           .reverse_each do |(offset, length, replacement), _index|
        bytes[offset, length] = replacement.b
      end
      bytes.force_encoding(output.encoding)
    end

    def edited_source(location, edits, insertions: true)
      start = location.start_offset
      replacements = edits.filter_map do |offset, length, replacement|
        next if !insertions && length.zero?

        source_edit(location, start, offset, length, replacement)
      end
      apply_edits(location.slice, replacements)
    end

    def source_edit(location, start, offset, length, replacement)
      return unless offset >= start && offset + length <= location.end_offset
      return if length.zero? && offset == location.end_offset

      [offset - start, length, replacement]
    end

    def each_node(program)
      pending = [program]
      while (node = pending.pop)
        pending.concat(node.compact_child_nodes)
        yield node
      end
    end
  end
  private_constant :SourceEdits
end
