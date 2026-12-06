# frozen_string_literal: true

class RouteFile
  # Validates and anchors route parameter expressions during the build.
  class ConstraintPattern
    def initialize(path)
      @path = path
    end

    def parse(value)
      return if value.is_a?(Prism::NilNode)

      invalid_settings unless value.is_a?(Prism::RegularExpressionNode)
      suffix = value.closing[1..]
      raise "#{@path}: constraint encoding modifiers /e, /s, and /n are unsupported" if suffix.match?(/[esn]/)
      if value.unescaped.match?(/(?:\A|[^\\])(?:\\\\)*\\g(?:<0>|'0')/)
        raise "#{@path}: constraint full-pattern recursion is unsupported"
      end

      compile_constraint(value)
    end

    private

    def compile_constraint(value)
      original = Regexp.new(value.unescaped, value.options)
      anchored_constraint(original)
    rescue RegexpError, ArgumentError
      invalid_settings
    end

    def anchored_constraint(original)
      Regexp.new("\\A(?:#{original.source})\\z", original.options)
    rescue RegexpError
      Regexp.new("\\A(?:#{original.source}\n)\\z", original.options)
    end

    def invalid_settings
      raise "#{@path}: invalid SETTINGS declaration"
    end
  end
  private_constant :ConstraintPattern
end
