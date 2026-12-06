# frozen_string_literal: true

class RouteFile
  # Checks the signatures and visibility of middleware declarations.
  class MiddlewareValidation
    def initialize(path, route)
      @path = path
      @definitions = route&.body&.body || []
    end

    def validate(settings)
      (settings&.fetch('middleware', {}) || {}).each_key do |name|
        definition, public_method = find_method(name)
        unless public_method && accepts_request?(definition)
          raise "#{@path}: missing public middleware method #{name} accepting one request"
        end
      end
    end

    private

    def find_method(name)
      definition = public_method = nil
      @definitions.each do |node|
        if method_definition?(node, name)
          definition = node
          public_method = true
        elsif visibility_call?(node)
          definition, public_method = apply_visibility(node, name, definition, public_method)
        end
      end
      [definition, public_method]
    end

    def method_definition?(node, name)
      node.is_a?(Prism::DefNode) && node.receiver.is_a?(Prism::SelfNode) && node.name == name
    end

    def visibility_call?(node)
      node.is_a?(Prism::CallNode) && (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)) &&
        %i[private_class_method public_class_method].include?(node.name)
    end

    def apply_visibility(node, name, definition, public_method)
      (node.arguments&.arguments || []).each do |argument|
        definition = argument if method_definition?(argument, name)
        matched = method_definition?(argument, name) || name_matches?(argument, name)
        public_method = node.name == :public_class_method if matched
      end
      [definition, public_method]
    end

    def name_matches?(argument, name)
      (argument.is_a?(Prism::SymbolNode) || argument.is_a?(Prism::StringNode)) && argument.unescaped == name.to_s
    end

    def accepts_request?(definition)
      parameters = definition&.parameters
      return false unless parameters

      positional_request?(parameters) && parameters.keywords.empty? && !parameters.keyword_rest
    end

    def positional_request?(parameters)
      parameters.requireds.size == 1 && parameters.optionals.empty? && !parameters.rest && parameters.posts.empty?
    end
  end
end
