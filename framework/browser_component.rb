require "prism"

module Facet
  BrowserComponent = Data.define(:name, :source, :owner, :adapter) do
    def self.from_ruby(source)
      name = File.basename(source, ".client.rb")
      raise "Invalid client component filename: #{source}" unless name.match?(/\A[a-z][a-z0-9_]*\z/)

      declarations = Prism.parse_file(source).value.statements.body
      owner = declarations.find { |node| node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::ClassNode) }
      raise "Expected a top-level Ruby class or module in #{source}" unless owner

      new(name, source, owner.constant_path.slice, owner.is_a?(Prism::ModuleNode) ? :module_update : :value)
    end
  end
end
