# frozen_string_literal: true

require_relative '../route_paths'
require_relative 'route_constraint_pattern'

class RouteFile
  # Interprets only the static hash supported by route declarations.
  class Settings
    def initialize(path)
      @path = path
    end

    def parse(hash)
      hash = literal_hash(hash, allow_freeze: true)

      hash.elements.each_with_object({}) do |entry, settings|
        key = settings_key(entry)
        invalid_settings if settings.key?(key)
        settings[key] = setting_value(key, entry.value)
      end
    end

    private

    def setting_value(key, value)
      case key
      when 'constraints' then constraints_value(value)
      when 'middleware' then middleware_value(value)
      when 'skip_middleware' then skip_value(value)
      else header_value(value)
      end
    end

    def settings_key(entry)
      invalid_settings unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)

      key = entry.key.unescaped
      invalid_settings unless %w[cache_control constraints middleware skip_middleware].include?(key)

      key
    end

    def middleware_value(node)
      literal_hash(node).elements.each_with_object({}) do |entry, result|
        name, selector = middleware_entry(entry)
        invalid_settings if result.key?(name)
        result[name] = selector
      end
    end

    def middleware_entry(entry)
      invalid_settings unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode) &&
                              entry.value.is_a?(Prism::SymbolNode)

      name = entry.key.unescaped.to_sym
      selector = entry.value.unescaped.to_sym
      validate_middleware_name(name, selector)
      [name, selector]
    end

    def validate_middleware_name(name, selector)
      invalid_settings if VERBS.include?(name) || !name.to_s.match?(/\A[a-z_]\w*[!?]?\z/)
      invalid_settings unless (VERBS + [:all]).include?(selector)
    end

    def skip_value(node)
      invalid_settings unless node.is_a?(Prism::ArrayNode) && node.opening_loc

      node.elements.map do |element|
        invalid_settings unless element.is_a?(Prism::SymbolNode)
        element.unescaped.to_sym
      end
    end

    def constraints_value(node)
      return if node.is_a?(Prism::NilNode)

      pattern = ConstraintPattern.new(@path)
      literal_hash(node).elements.each_with_object({}) do |entry, constraints|
        key = constraint_key(entry)
        invalid_settings if constraints.key?(key)
        constraints[key] = pattern.parse(entry.value)
      end
    end

    def literal_hash(node, allow_freeze: false)
      node = node.receiver if allow_freeze && freeze_call?(node)
      invalid_settings unless node.is_a?(Prism::HashNode) && node.opening_loc

      node
    end

    def constraint_key(entry)
      invalid_settings unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)

      key = entry.key.unescaped
      invalid_settings unless Facet::PARAMETER_SEGMENT.match?("[#{key}]")
      key
    end

    def header_value(node)
      return if node.is_a?(Prism::NilNode)

      invalid_settings unless node.is_a?(Prism::StringNode)
      text = node.unescaped
      invalid_settings if !text.valid_encoding? || text.strip.empty? || text.b.match?(/[\x00-\x08\x0a-\x1f\x7f]/)

      text
    end

    def invalid_settings
      raise "#{@path}: invalid SETTINGS declaration"
    end

    def freeze_call?(node)
      node.is_a?(Prism::CallNode) && node.name == :freeze && node.call_operator_loc&.slice == '.' &&
        node.arguments.nil? && node.block.nil?
    end
  end
  private_constant :Settings
end
