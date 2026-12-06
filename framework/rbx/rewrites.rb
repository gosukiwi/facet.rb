# frozen_string_literal: true

class RBX
  # Resolves imports and establishes the mail-render scope without moving source locations.
  module Rewrites
    private

    def import_edits(program)
      replacements = []
      each_node(program) do |node|
        next unless import_call?(node)

        literal = import_argument(node)
        location = literal.location
        resolved = yield(literal.unescaped, location.start_line)
        replacements << [location.start_offset, location.length, resolved.dump]
      end
      replacements
    end

    def import_call?(node)
      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :require_relative
    end

    def import_argument(node)
      arguments = node.arguments&.arguments || []
      literal = arguments.first
      return literal if arguments.length == 1 && literal.is_a?(Prism::StringNode)

      raise "#{@path}:#{node.location.start_line}: require_relative needs a literal path in RBX"
    end

    def mail_render_edits(program)
      edits = []
      each_node(program) do |node|
        edits.concat(mail_scope(node)) if node.is_a?(Prism::DefNode) && node.name == :render
      end
      edits
    end

    def mail_scope(node)
      previous = '__facet_previous_mail_render'
      previous += '_' while node.locals.include?(previous.to_sym)
      # Preserve any rescue or ensure clauses already in the render body.
      start = "; #{previous} = ::Fiber[:facet_mail_render]; ::Fiber[:facet_mail_render] = true; begin; "
      finish = "; end; ensure; ::Fiber[:facet_mail_render] = #{previous}; "
      mail_defaults(node.parameters, start, finish) + mail_body(node, start, finish)
    end

    def mail_defaults(parameters, start, finish)
      return [] unless parameters

      # Default arguments run before the method body establishes the mail scope.
      defaults = parameters.optionals + parameters.keywords.grep(Prism::OptionalKeywordParameterNode)
      defaults.flat_map do |parameter|
        location = parameter.value.location
        [[location.start_offset, 0, "(begin#{start}"], [location.end_offset, 0, "#{finish}end)"]]
      end
    end

    def mail_body(node, start, finish)
      if node.equal_loc
        [[node.equal_loc.start_offset, node.equal_loc.length, start],
         [node.location.end_offset, 0, "#{finish}end"]]
      else
        header = node.rparen_loc || node.parameters&.location || node.name_loc
        [[header.end_offset, 0, start], [node.end_keyword_loc.start_offset, 0, finish]]
      end
    end
  end
  private_constant :Rewrites
end
