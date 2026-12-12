# frozen_string_literal: true

class RBX
  # Validates JavaScript interop callback symbols in client component methods.
  module ClientJsHandlers
    CALLBACK_KEYS = %w[on_result on_error].freeze

    private

    def validate_js_handlers(methods)
      methods.each_value do |method|
        each_node(method) { |node| validate_js_call(node, methods) if node.is_a?(Prism::CallNode) }
      end
    end

    def validate_js_call(node, methods)
      validate_js_callback_call(node, methods) if js_callback_call?(node)
      keyword_hashes(node).each { |hash| validate_keyword_callbacks(hash, methods) }
    end

    def keyword_hashes(node)
      args = node.arguments&.arguments
      return [] unless args

      args.grep(Prism::KeywordHashNode)
    end

    def validate_keyword_callbacks(hash, methods)
      hash.elements.each do |option|
        next unless callback_option?(option)

        validate_js_target(option.value, methods, option.key.unescaped)
      end
    end

    def callback_option?(option)
      option.is_a?(Prism::AssocNode) &&
        option.key.is_a?(Prism::SymbolNode) &&
        CALLBACK_KEYS.include?(option.key.unescaped) &&
        option.value.is_a?(Prism::SymbolNode)
    end

    def js_callback_call?(node)
      return false unless node.name == :callback

      receiver = node.receiver
      receiver.is_a?(Prism::CallNode) && receiver.name == :js && receiver.arguments.nil? &&
        (receiver.receiver.nil? || receiver.receiver.is_a?(Prism::SelfNode))
    end

    def validate_js_callback_call(node, methods)
      first = node.arguments&.arguments&.first
      validate_js_target(first, methods, 'js.callback') if first.is_a?(Prism::SymbolNode)
    end

    def validate_js_target(symbol_node, methods, source)
      sym = symbol_node.unescaped.to_sym
      raise "#{@path}:#{symbol_node.location.start_line}: unknown #{source} handler #{sym}" unless methods.key?(sym)
      return if valid_js_handler_parameters?(methods.fetch(sym).parameters)

      raise "#{@path}:#{symbol_node.location.start_line}: " \
            "#{source} handler #{sym} must accept 0 or 1 positional parameter"
    end

    def valid_js_handler_parameters?(parameters)
      return true unless parameters
      return false if parameters.keywords.any? { |kw| kw.is_a?(Prism::RequiredKeywordParameterNode) }

      required_positional = parameters.requireds.size + parameters.posts.size
      return required_positional <= 1 if parameters.rest

      required_positional + parameters.optionals.size <= 1
    end
  end
  private_constant :ClientJsHandlers
end
