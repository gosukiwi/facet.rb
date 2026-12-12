# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'open3'
require_relative 'mail_stylesheet'

# Compiles app CSS modules and records the generated class names.
class CSSModules
  Stylesheet = Data.define(:code, :classes)
  private_constant :Stylesheet

  def initialize(root, build)
    @root = root
    @assets = File.join(build, 'assets')
    @modules = {}
  end

  def import(source, line, requested)
    location = "#{source}:#{line}"
    path = resolve(source, requested, location)
    relative = path.delete_prefix("#{@root}/")
    return Stylesheet.new(nil, MailStylesheet.new(path).exports) if requested.end_with?('.mail.css')

    @modules[relative] ||= compile(relative, location)
  end

  def write_assets
    global = File.join(@root, 'assets/global.css')
    if File.file?(global)
      FileUtils.mkdir_p(@assets)
      FileUtils.cp(global, @assets)
    end
    unless @modules.empty?
      FileUtils.mkdir_p(@assets)
      File.write(File.join(@assets, 'modules.css'), @modules.values.map(&:code).join("\n"))
    end
    @modules.size
  end

  private

  def resolve(source, requested, location)
    unless import_path?(requested)
      raise "#{location}: import_css needs a relative path ending in .module.css or .mail.css"
    end

    path = existing_path(source, requested, location)
    raise "#{location}: CSS module imports must be inside the app directory" unless path.start_with?("#{@root}/")

    path
  end

  def import_path?(path)
    path.start_with?('./', '../') && path.end_with?('.module.css', '.mail.css') && !path.include?("\0")
  end

  def existing_path(source, requested, location)
    path = File.expand_path(requested, File.dirname(source))
    return File.realpath(path) if File.file?(path)

    kind = requested.end_with?('.mail.css') ? 'mail stylesheet' : 'CSS module'
    raise "#{location}: cannot find #{kind} #{requested.inspect}"
  end

  def compile(relative, location)
    # Lightning CSS hashes the input filename. A relative path keeps selectors
    # stable across checkouts and distinct across files within the app.
    stdout, stderr, status = Open3.capture3(executable, "./#{relative}", '--css-modules', chdir: @root)
    raise "#{location}: could not compile CSS module #{relative.inspect}: #{stderr.strip}" unless status.success?

    sheet = JSON.parse(stdout)
    code = sheet.fetch('code')
    diagnostic = "#{location}: CSS module #{relative.inspect}"
    if (rule = unsupported_rule(code))
      raise "#{diagnostic} cannot use #{rule} in the combined stylesheet"
    end

    Stylesheet.new(code, Composition.new(sheet.fetch('exports'), diagnostic).classes)
  end

  def unsupported_rule(code)
    # Lightning CSS puts top-level rules at the start of the line and indents
    # nested rules. Skip escapes, strings, and preserved license comments.
    tokens = %r{
      /\*.*?\*/ |
      \\. |
      "(?:\\.|[^"\\])*" |
      '(?:\\.|[^'\\])*' |
      ^(@(?:import|namespace))(?=\s)
    }mx
    code.scan(tokens) { |(rule)| return rule if rule }
    nil
  end

  def executable
    @executable ||= begin
      root = File.expand_path('..', __dir__)
      packaged = File.join(root, 'libexec', 'lightningcss')
      File.executable?(packaged) ? packaged : checkout_executable(root)
    end
  end

  def checkout_executable(root)
    native = File.join(root, 'node_modules', "lightningcss-cli-#{platform}", 'lightningcss')
    raise 'Missing Lightning CSS. Run npm ci in the Facet source checkout.' unless File.executable?(native)

    native
  end

  def platform
    case RUBY_PLATFORM
    when /\Aarm64-darwin/ then 'darwin-arm64'
    when /\Ax86_64-linux/ then 'linux-x64-gnu'
    when /\A(?:aarch64|arm64)-linux/ then 'linux-arm64-gnu'
    else raise 'CSS modules require Apple Silicon macOS or Linux x86_64/arm64'
    end
  end

  # Resolves local and global class composition from Lightning CSS exports.
  class Composition
    def initialize(exports, diagnostic)
      @exports = exports
      @diagnostic = diagnostic
      @names = exports.values.to_h { |export| [export.fetch('name'), true] }
      @composition = exports.to_h { |local, export| references(local, export) }
    end

    def classes
      @exports.transform_values { |export| expand_classes(export.fetch('name')) }
    end

    private

    def references(local, export)
      scoped = export.fetch('name')
      pairs = export.fetch('composes').map { |entry| validate(entry, local, scoped) }
      [scoped, pairs]
    end

    def validate(entry, local, scoped)
      type = entry.fetch('type')
      name = entry.fetch('name')
      raise "#{@diagnostic} uses composes from another file" unless %w[local global].include?(type)

      check_local(name, local, scoped) if type == 'local'
      [type, name]
    end

    def check_local(name, local, scoped)
      return if @names[name]

      missing = name.delete_prefix(scoped.delete_suffix(local))
      raise "#{@diagnostic} export #{local.inspect} composes unknown local export #{missing.inspect}"
    end

    def expand_classes(name)
      pending = [['local', name]]
      seen = {}
      until pending.empty?
        reference = pending.pop
        next if seen[reference]

        seen[reference] = true
        type, current = reference
        pending.concat(@composition.fetch(current).reverse) if type == 'local'
      end
      seen.keys.map(&:last).uniq.join(' ')
    end
  end
  private_constant :Composition
end
