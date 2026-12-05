require "fileutils"
require "pathname"
require_relative "rbx"
require_relative "css_modules"
require_relative "javascript_pins"

class BuildViews
  attr_reader :javascript_import_map

  def initialize(root, build)
    @root = File.realpath(root)
    @build = File.realpath(build)
    @compiled_views = {}
    @client_views = {}
    @styles = CSSModules.new(@root, @build)
    @javascript_import_map = Facet::JavaScriptPins.new(@root).import_map_html
  end

  def browser_components
    @client_views.values.sort_by(&:name)
  end

  def write_stylesheets
    @styles.write_assets
  end

  def compile(source)
    return @compiled_views.fetch(source) if @compiled_views.key?(source)

    path = source.delete_prefix("#{@root}/")
    output = File.join(@build, "views", path.delete_suffix(".rbx") + ".rb")
    @compiled_views[source] = output
    FileUtils.mkdir_p(File.dirname(output))
    client = client_component(source)
    browser_output = "#{output}.browser.rb" if client
    @client_views[client] = nil if client # Reserve the name while resolving nested imports.
    resolve_css = ->(requested, line) { @styles.import(source, line, requested) }
    compiled = RBX.new(File.read(source), source).compile(client: client, browser_output: browser_output,
                                                         resolve_css: resolve_css, javascript_import_map: @javascript_import_map) do |requested, line|
      resolve_view_import(source, output, requested, line)
    end
    @client_views[client] = compiled.browser_component if client
    File.write(output, compiled.server_source)
    output
  end

  private

  def client_component(source)
    return unless source.end_with?(".client.rbx")

    name = File.basename(source, ".client.rbx")
    raise "#{source}: invalid client component name" unless name.match?(/\A[a-z][a-z0-9_]*\z/)
    if @client_views.key?(name)
      raise "#{source}: duplicate client component #{name}"
    end
    name
  end

  def resolve_view_import(source, output, requested, line)
    base = File.expand_path(requested, File.dirname(source))
    target = [base, "#{base}.rb"].find { |candidate| File.file?(candidate) }
    raise "#{source}:#{line}: cannot find require_relative #{requested.inspect}" unless target

    target = File.realpath(target)
    if target.end_with?(".rbx")
      unless target.start_with?("#{@root}/")
        raise "#{source}:#{line}: RBX imports must be inside the app directory"
      end
      target = compile(target)
    end

    Pathname.new(target).relative_path_from(Pathname.new(File.dirname(output))).to_s
  end
end
