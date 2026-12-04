require "pathname"

source, output, value_method = ARGV
value_method ||= "value"
abort "Expected a value or label method" unless %w[value label].include?(value_method)
code = File.read(source)
declaration, name = code.match(/^(class|module) ([A-Z][A-Za-z0-9_]*)$/)&.captures
abort "Expected a top-level Ruby class or module in #{source}" unless name

if declaration == "module"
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

directory = Pathname.new(output).dirname.realpath
import = Pathname.new(source).realpath.relative_path_from(directory).to_s
imports = [import]
if code.include?("def self.ruby_jsx_mount(data)")
  imports.unshift(*%w[html browser/event browser/form_response].map { |path| Pathname.new(File.join(__dir__, path)).relative_path_from(directory).to_s })
  initialize_component = "#{name}.ruby_jsx_mount(text)"
  display = "ruby_jsx_html"
  update = <<~RUBY
    payload = JSON.parse(text)
    handler = payload.fetch("handler").to_s
    if payload.fetch("type").to_s == "response"
      response = RubyJSXFormResponse.new(payload.fetch("status").to_i, payload.fetch("body"))
      instance.ruby_jsx_dispatch(handler, response)
      return JSON.generate({"markup" => instance.ruby_jsx_html, "location" => response.location})
    end
    instance.ruby_jsx_dispatch(handler, RubyJSXEvent.new(payload))
  RUBY
  unmount = "instance.ruby_jsx_unmount"
else
  initialize_component = "#{name}.new(text)"
  display = "#{value_method}.to_s"
  update = "instance.update(text)"
end

File.write(output, <<~RUBY)
  #{imports.map { |path| "require_relative #{path.dump}" }.join("\n")}

  #{adapter}
  module RubyJSXClient
    INSTANCES = {}
    NEXT_HANDLE = [0]

    #: (String) -> Integer
    def self.mount(text)
      handle = NEXT_HANDLE[0]
      NEXT_HANDLE[0] = handle + 1
      INSTANCES[handle] = #{initialize_component}
      handle
    end

    #: (Integer) -> String
    def self.value(handle)
      INSTANCES.fetch(handle).#{display}
    end

    #: (Integer, String) -> String
    def self.update(handle, text)
      instance = INSTANCES.fetch(handle)
  #{update.lines.map { |line| "    #{line}" }.join.rstrip}
      instance.#{display}
    end

    #: (Integer) -> void
    def self.unmount(handle)
      instance = INSTANCES.fetch(handle)
      #{unmount}
      INSTANCES.delete(handle)
      nil
    end
  end
RUBY
