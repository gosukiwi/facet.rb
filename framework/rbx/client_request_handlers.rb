# frozen_string_literal: true

class RBX
  # Finds callbacks from client request calls and validates the supported options.
  module ClientRequestHandlers
    OPTIONS = {
      get: %w[as query on_response slot].freeze,
      post: %w[fields on_response slot].freeze
    }.freeze

    private

    def request_handlers(methods)
      handlers = []
      methods.each_value do |method|
        each_node(method) { |node| handlers << request_handler(node) if request_call?(node) }
      end
      handlers
    end

    def request_call?(node)
      node.is_a?(Prism::CallNode) && OPTIONS.key?(node.name) && request_receiver?(node.receiver)
    end

    def request_receiver?(receiver)
      receiver.is_a?(Prism::CallNode) && receiver.name == :request && receiver.arguments.nil? &&
        (receiver.receiver.nil? || receiver.receiver.is_a?(Prism::SelfNode))
    end

    def request_handler(node)
      values = request_options(node)
      callback = values['on_response']
      return callback.unescaped if callback.is_a?(Prism::SymbolNode) && required_request_options?(node.name, values)

      request_error(node, 'requires its options and a literal on_response: callback symbol')
    end

    def required_request_options?(verb, values)
      return values.key?('fields') if verb == :post

      serialization = values['as']
      serialization.is_a?(Prism::SymbolNode) && serialization.unescaped == 'json'
    end

    def request_options(node)
      args = node.arguments&.arguments || []
      options = args.last
      unless args.size == 2 && options.is_a?(Prism::KeywordHashNode)
        request_error(node, 'expects a URL and keyword options')
      end

      options.elements.to_h { |option| [request_option_key(node, option), option.value] }
    end

    def request_option_key(node, option)
      if option.is_a?(Prism::AssocNode) && option.key.is_a?(Prism::SymbolNode)
        key = option.key.unescaped
        return key if OPTIONS.fetch(node.name).include?(key)
      end

      raise "#{@path}:#{node.location.start_line}: unsupported request.#{node.name} keyword"
    end

    def request_error(node, message)
      raise "#{@path}:#{node.location.start_line}: request.#{node.name} #{message}"
    end
  end
  private_constant :ClientRequestHandlers
end
