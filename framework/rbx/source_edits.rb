# frozen_string_literal: true

class RBX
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
