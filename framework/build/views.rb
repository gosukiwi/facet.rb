# frozen_string_literal: true

require 'fileutils'
require 'pathname'
require_relative '../rbx'
require_relative '../css_modules'
require_relative '../javascript_pins'

# Compiles RBX views and collects their server and browser assets.
class BuildViews # rubocop:disable Metrics/ClassLength
  attr_reader :javascript_import_map

  def initialize(root, build, mail_only: false, route_paths: nil, development: false)
    @route_paths = route_paths
    @development = development
    @root = File.realpath(root)
    @build = File.realpath(build)
    @compiled_views = {}
    @compiled_helpers = {}
    @client_views = {}
    @styles = CSSModules.new(@root, @build)
    @javascript_import_map = Facet::JavaScriptPins.new(@root).import_map_html unless mail_only
  end

  def compile_mailers
    return @compiled_mailers.dup if @compiled_mailers
    # Both modes share cached RBX paths, so validate mail imports before any web output is cached.
    raise 'Compile mail views before other RBX views' unless @compiled_views.empty?

    @mail_templates = Dir.glob('mailers/**/*.rbx', base: @root).filter_map do |path|
      source = File.join(@root, path)
      File.realpath(source) if File.file?(source)
    end
    @compiled_mailers = @mail_templates.map do |source|
      compile_view(source, mail: true).delete_prefix("#{@build}/")
    end
    @compiled_mailers.dup
  end

  def browser_components
    @client_views.values.sort_by(&:name)
  end

  def write_stylesheets
    @styles.write_assets
  end

  def compile(source)
    compile_view(source, mail: false)
  end

  private

  def compile_view(source, mail:)
    raise "#{source}: client components are not allowed in mail views" if mail && source.end_with?('.client.rbx')
    return @compiled_views.fetch(source) if @compiled_views.key?(source)

    output = reserve_output(source)
    client = client_component(source)
    @client_views[client] = nil if client # Reserve the name while resolving nested imports.
    compiled = compile_rbx(source, output, client, mail: mail)
    @client_views[client] = compiled.browser_component if client
    @compiled_helpers[source] = compiled.helpers
    File.write(output, compiled.server_source)
    output
  end

  def reserve_output(source)
    path = source.delete_prefix("#{@root}/")
    raise "#{source}: RBX views must be inside the app directory" if path == source

    output = File.join(@build, 'views', "#{path.delete_suffix('.rbx')}.rb")
    @compiled_views[source] = output
    FileUtils.mkdir_p(File.dirname(output))
    output
  end

  def compile_rbx(source, output, client, mail:)
    browser_output = "#{output}.browser.rb" if client
    mail_view = @mail_templates.include?(source) ? :template : :dependency if mail
    compiler = RBX.new(File.read(source), source)
    compiler.compile(client: client, browser_output: browser_output, resolve_css: resolve_css(source, mail),
                     javascript_import_map: @javascript_import_map, mail: mail_view,
                     route_paths: @route_paths, development: @development) do |requested, line|
      resolve_view_import(source, output, requested, line, mail: mail)
    end
  end

  def resolve_css(source, mail)
    lambda do |requested, line|
      if mail && !requested.end_with?('.mail.css')
        raise "#{source}:#{line}: CSS module imports are not allowed in mail views"
      end

      @styles.import(source, line, requested)
    end
  end

  def client_component(source)
    return unless source.end_with?('.client.rbx')

    name = File.basename(source, '.client.rbx')
    raise "#{source}: invalid client component name" unless name.match?(/\A[a-z][a-z0-9_]*\z/)
    raise "#{source}: duplicate client component #{name}" if @client_views.key?(name)

    name
  end

  def resolve_view_import(source, output, requested, line, mail:)
    target = import_target(source, requested, line)
    helpers = nil
    if target.end_with?('.rbx')
      helpers = import_helpers(target, source, line, requested, mail: mail)
      target = @compiled_views.fetch(target)
    end
    path = relative_path(target, output)
    helpers ? RBX::ImportResolution.new(path: path, helpers: helpers) : path
  end

  def import_target(source, requested, line)
    base = File.expand_path(requested, File.dirname(source))
    target = [base, "#{base}.rb"].find { |candidate| File.file?(candidate) }
    raise "#{source}:#{line}: cannot find require_relative #{requested.inspect}" unless target

    File.realpath(target)
  end

  def import_helpers(target, source, line, requested, mail:)
    compile_import(target, source, line, requested, mail: mail)
    @compiled_helpers[target] || { names: {}, qualified: {} }
  end

  def relative_path(target, output)
    Pathname.new(target).relative_path_from(Pathname.new(File.dirname(output))).to_s
  end

  def compile_import(target, source, line, requested, mail:)
    raise "#{source}:#{line}: RBX imports must be inside the app directory" unless target.start_with?("#{@root}/")

    if mail && target.end_with?('.client.rbx')
      raise "#{source}:#{line}: #{requested.inspect} imports a client component, which is not allowed in mail views"
    end

    compile_view(target, mail: mail)
  end
end
