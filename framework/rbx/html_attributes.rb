# frozen_string_literal: true

class RBX
  # Compiles HTML attributes and the event bindings specific to client components.
  module HTMLAttributes
    SYMBOL_EXPRESSION = /\A\(\s*:([a-z_][a-z0-9_]*)\s*\)\z/

    private

    def html_opening(tag)
      explicit = explicit_attributes(tag)
      adapter = adapter_attribute(tag.name, explicit)
      validate_start_handler(tag.name, explicit) if @client && !adapter
      return html_opening_with_spreads(tag, adapter) if spread_attributes?(tag)

      html_opening_without_spreads(tag, adapter)
    end

    def html_opening_without_spreads(tag, adapter)
      attributes = tag.attributes.map { |entry| html_attribute(tag.name, entry, adapter) }
      ["<#{tag.name}".dump, *attributes, '">"']
    end

    def html_opening_with_spreads(tag, adapter)
      builder = "HTML::Attributes.new(#{tag.name.dump})"
      tag.attributes.each do |entry|
        builder = spread_opening_step(tag, entry, adapter, builder)
      end
      ["<#{tag.name}".dump, "#{builder}.to_s", '">"']
    end

    def spread_opening_step(tag, entry, adapter, builder)
      return "#{builder}.spread(#{entry.expression})" if spread_entry?(entry)

      key, value, literal = rewrite_attribute(tag.name, entry, adapter)
      argument = literal ? literal.dump : value
      "#{builder}.set(#{key.dump}, #{argument})"
    end

    def adapter_attribute(name, attributes)
      adapter = attributes.find { |entry| entry.first == 'js_adapter' }
      return unless adapter

      error('js_adapter requires a client component HTML container') unless adapter_container?(name)
      unless adapter.last&.match?(/\A[a-z][a-z0-9_]*\z/)
        error('js_adapter expects a literal adapter name using lowercase letters, digits, or underscores')
      end
      adapter
    end

    def adapter_container?(name)
      @client && !Markup::VOID.include?(name) && !Markup::RAW_TEXT.include?(name)
    end

    def validate_start_handler(name, attributes)
      names = attributes.map(&:first)
      return unless names.include?('on_request_start')
      return if name == 'form' && names.include?('on_response')

      error('on_request_start requires a form with on_response')
    end

    def html_attribute(name, entry, adapter)
      key, value, literal = rewrite_attribute(name, entry, adapter)
      literal ? HTML.attribute(key, literal).dump : "HTML.attribute(#{key.dump}, #{value})"
    end

    def rewrite_attribute(name, entry, adapter)
      key, value, literal = entry
      return adapter_binding(entry) if adapter && %w[js_adapter options].include?(key)
      return reference_binding(value, literal) if @client && key == 'ref'
      return event_binding(name, key, value, adapter) if @client && key.start_with?('on_')

      entry
    end

    def adapter_binding(entry)
      key, value, literal = entry
      return ['data-ruby-adapter', value, literal] if key == 'js_adapter'

      ['data-ruby-adapter-options', "JSON.generate(#{value})", nil]
    end

    def reference_binding(value, literal)
      name = value[SYMBOL_EXPRESSION, 1]
      error('ref expects a literal name symbol') unless name && !literal

      ['data-ruby-ref', "#{name.dump}#{"\n" * value.count("\n")}", nil]
    end

    def event_binding(name, key, value, adapter)
      handler = value[SYMBOL_EXPRESSION, 1]
      error("#{key} expects a method symbol") unless handler

      @handlers << handler
      type = key.delete_prefix('on_').tr('_', '-')
      error("invalid event name #{key}") unless type.match?(/\A[a-z][a-z0-9-]*\z/)
      attribute = adapter ? "data-ruby-adapter-on-#{type}" : event_attribute(name, key, type, handler)
      [attribute, "#{handler.dump}#{"\n" * value.count("\n")}", nil]
    end

    def event_attribute(name, key, type, handler)
      error('on_response can only be used on a form') if type == 'response' && name != 'form'
      if key == 'on_request_start'
        @request_start_handlers << handler
        return 'data-ruby-form-request-start'
      end

      @events << (type == 'response' ? 'submit' : type)
      "data-ruby-on-#{type}"
    end
  end
  private_constant :HTMLAttributes
end
