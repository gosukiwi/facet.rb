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

    inherited = directory == '.' ? {} : self.for(File.dirname(directory)).dup
    file = @declarations[directory]
    remove(inherited, file)
    append(inherited, file)
    @resolved[directory] = inherited
  end

  def source_for(directory, method)
    self.for(directory).filter_map do |name, (selector, owner)|
      next unless selector == :all || selector.to_s.upcase == method

      ["middleware_response = #{owner}.#{name}(request)",
       'unless middleware_response.nil?',
       '  raise "invalid middleware response" unless middleware_response.is_a?(Response)',
       "  #{yield('middleware_response')}",
       'end']
    end.flatten
  end

  private

  def remove(inherited, file)
    return unless file&.settings

    names = file.settings.fetch('skip_middleware', [])
    names.each do |name|
      raise "#{file.path}: unknown inherited middleware #{name}" unless inherited.key?(name)

      inherited.delete(name)
    end
  end

  def append(inherited, file)
    (file&.settings&.fetch('middleware', {}) || {}).each do |name, selector|
      raise "#{file.path}: duplicate middleware #{name}" if inherited.key?(name)

      inherited[name] = [selector, file.name]
    end
  end
end
