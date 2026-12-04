module Facet
  BrowserComponent = Data.define(:name, :source, :owner, :adapter) do
    def self.from_ruby(source)
      name = File.basename(source, ".client.rb")
      raise "Invalid client component filename: #{source}" unless name.match?(/\A[a-z][a-z0-9_]*\z/)

      declaration, owner = File.read(source).match(/^(class|module) ([A-Z][A-Za-z0-9_]*)$/)&.captures
      raise "Expected a top-level Ruby class or module in #{source}" unless owner

      new(name, source, owner, declaration == "module" ? :module_update : :value)
    end
  end
end
