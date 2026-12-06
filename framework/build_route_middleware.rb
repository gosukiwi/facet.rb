# frozen_string_literal: true

# Resolves middleware inheritance for every declared directory.
class BuildRouteMiddleware
  def initialize(declarations)
    @declarations = declarations
    @resolved = {}
  end

  def validate
    @declarations.each_key { |directory| self.for(directory) }
  end

  def for(directory)
    return @resolved[directory] if @resolved.key?(directory)

    inherited = directory == '.' ? [] : self.for(File.dirname(directory)).dup
    file = @declarations[directory]
    remove(inherited, file)
    append(inherited, file)
    @resolved[directory] = inherited
  end

  private

  def remove(inherited, file)
    return unless file&.settings

    names = file.settings.fetch('skip_middleware', [])
    names.each do |name|
      raise "#{file.path}: unknown inherited middleware #{name}" unless inherited.any? { |item| item[0] == name }

      inherited.reject! { |item| item[0] == name }
    end
  end

  def append(inherited, file)
    (file&.settings&.fetch('middleware', {}) || {}).each do |name, selector|
      raise "#{file.path}: duplicate middleware #{name}" if inherited.any? { |item| item[0] == name }

      inherited << [name, selector, file.name]
    end
  end
end
