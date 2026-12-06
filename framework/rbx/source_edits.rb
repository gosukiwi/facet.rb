# frozen_string_literal: true

class RBX
  # Applies byte-offset replacements without changing the compiled source encoding.
  module SourceEdits
    private

    def apply_edits(output, edits)
      bytes = output.b
      edits.sort_by { |offset, length, _replacement| [offset, length] }.reverse_each do |offset, length, replacement|
        bytes[offset, length] = replacement.b
      end
      bytes.force_encoding(output.encoding)
    end

    def edited_source(location, edits)
      start = location.start_offset
      replacements = edits.filter_map do |offset, length, replacement|
        [offset - start, length, replacement] if offset >= start && offset + length <= location.end_offset
      end
      apply_edits(location.slice, replacements)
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
