require "fileutils"
require "pathname"
require_relative "rbx"
require_relative "css_modules"
require_relative "javascript_pins"

class BuildViews
  attr_reader :javascript_import_map

  def initialize(root, build, mail_only: false)
    @root = File.realpath(root)
    @build = File.realpath(build)
    @compiled_views = {}
    @client_views = {}
    @mail_component_tags = []
    @styles = CSSModules.new(@root, @build)
    @javascript_import_map = Facet::JavaScriptPins.new(@root).import_map_html unless mail_only
  end

  def compile_mailers
    Dir.glob("mailers/**/*.rbx", base: @root).filter_map do |path|
      source = File.join(@root, path)
      next unless File.file?(source)

      output = compile(File.realpath(source), mail: true)
      output.delete_prefix("#{@build}/")
    end
  end

  def validate_mail_components
    return if @mail_component_tags.empty?

    client_owners = browser_components.map { |component| component.owner.delete_prefix("::") }
    @mail_component_tags.each do |source, line, name|
      if client_owners.include?(name)
        raise "#{source}:#{line}: client component <#{name}> is not allowed in mail views"
      end
    end
  end

  def browser_components
    @client_views.values.sort_by(&:name)
  end

  def write_stylesheets
    @styles.write_assets
  end

  def compile(source, mail: false)
    if mail && source.end_with?(".client.rbx")
      raise "#{source}: client components are not allowed in mail views"
    end
    return @compiled_views.fetch(source) if @compiled_views.key?(source)

    path = source.delete_prefix("#{@root}/")
    raise "#{source}: RBX views must be inside the app directory" if path == source

    output = File.join(@build, "views", path.delete_suffix(".rbx") + ".rb")
    @compiled_views[source] = output
    FileUtils.mkdir_p(File.dirname(output))
    client = client_component(source)
    browser_output = "#{output}.browser.rb" if client
    @client_views[client] = nil if client # Reserve the name while resolving nested imports.
    resolve_css = ->(requested, line) do
      raise "#{source}:#{line}: CSS module imports are not allowed in mail views" if mail

      @styles.import(source, line, requested)
    end
    import_map = @javascript_import_map unless mail
    track_tag = ->(name, line) { @mail_component_tags << [source, line, name] } if mail
    compiled = RBX.new(File.read(source), source).compile(client: client, browser_output: browser_output,
                                                         resolve_css: resolve_css, javascript_import_map: import_map,
                                                         on_component_tag: track_tag) do |requested, line|
      resolve_view_import(source, output, requested, line, mail: mail)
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

  def resolve_view_import(source, output, requested, line, mail:)
    base = File.expand_path(requested, File.dirname(source))
    target = [base, "#{base}.rb"].find { |candidate| File.file?(candidate) }
    raise "#{source}:#{line}: cannot find require_relative #{requested.inspect}" unless target

    target = File.realpath(target)
    if target.end_with?(".rbx")
      unless target.start_with?("#{@root}/")
        raise "#{source}:#{line}: RBX imports must be inside the app directory"
      end
      if mail && target.end_with?(".client.rbx")
        raise "#{source}:#{line}: #{requested.inspect} imports a client component, which is not allowed in mail views"
      end
      target = compile(target, mail: mail)
    end

    Pathname.new(target).relative_path_from(Pathname.new(File.dirname(output))).to_s
  end
end
