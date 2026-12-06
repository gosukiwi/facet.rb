# frozen_string_literal: true

# Resolves settings inherited from route declarations in ancestor directories.
class RouteSettings
  def initialize(declarations)
    @declarations = declarations
  end

  def for(directory)
    parts = directory == '.' ? [] : directory.split('/')
    (0..parts.length).each_with_object({}) do |length, result|
      dir = length.zero? ? '.' : File.join(*parts.take(length))
      settings = @declarations[dir]&.settings
      merge(result, settings) if settings
    end
  end

  private

  def merge(result, settings)
    settings.each do |key, value|
      case key
      when 'cache_control' then result[key] = value
      when 'constraints' then result[key] = value && (result[key] || {}).merge(value)
      end
    end
  end
end
