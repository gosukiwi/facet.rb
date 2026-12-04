require "pathname"

source, output, value_method = ARGV
value_method ||= "value"
abort "Expected a value or label method" unless %w[value label].include?(value_method)
declaration, name = File.read(source).match(/^(class|module) ([A-Z][A-Za-z0-9_]*)$/)&.captures
abort "Expected a top-level Ruby class or module in #{source}" unless name

if declaration == "module"
  # Keep supporting stateless components that export self.update.
  adapter = <<~RUBY
    class RubyJSXLegacyComponent
      attr_reader :value

      def initialize(text)
        @value = #{name}.update(text)
      end

      def update(text)
        @value = #{name}.update(text)
      end
    end
  RUBY
  name = "RubyJSXLegacyComponent"
  value_method = "value"
end

import = Pathname.new(source).realpath.relative_path_from(Pathname.new(output).dirname.realpath).to_s
File.write(output, <<~RUBY)
  require_relative #{import.dump}

  #{adapter}
  module RubyJSXClient
    INSTANCES = []

    #: (String) -> Integer
    def self.mount(text)
      INSTANCES << #{name}.new(text)
      INSTANCES.length - 1
    end

    #: (Integer) -> String
    def self.value(handle)
      INSTANCES.fetch(handle).#{value_method}.to_s
    end

    #: (Integer, String) -> String
    def self.update(handle, text)
      instance = INSTANCES.fetch(handle)
      instance.update(text)
      instance.#{value_method}.to_s
    end
  end
RUBY
