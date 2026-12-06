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
    unless requested.start_with?('./',
                                 '../') && (requested.end_with?('.module.css') || requested.end_with?('.mail.css')) && !requested.include?("\0")
      raise "#{source}:#{line}: import_css needs a relative path ending in .module.css or .mail.css"
    end

    path = File.expand_path(requested, File.dirname(source))
    unless File.file?(path)
      kind = requested.end_with?('.mail.css') ? 'mail stylesheet' : 'CSS module'
      raise "#{source}:#{line}: cannot find #{kind} #{requested.inspect}"
    end

    path = File.realpath(path)
    raise "#{source}:#{line}: CSS module imports must be inside the app directory" unless path.start_with?("#{@root}/")

    relative = path.delete_prefix("#{@root}/")
    return Stylesheet.new(nil, MailStylesheet.new(path).exports) if requested.end_with?('.mail.css')

    @modules[relative] ||= compile(relative, "#{source}:#{line}")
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

    Stylesheet.new(code, export_classes(sheet.fetch('exports'), diagnostic))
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

  def export_classes(exports, diagnostic)
    names = exports.values.to_h { |export| [export.fetch('name'), true] }
    compositions = exports.to_h do |local, export|
      scoped = export.fetch('name')
      references = export.fetch('composes').map do |entry|
        type = entry.fetch('type')
        name = entry.fetch('name')
        raise "#{diagnostic} uses composes from another file" unless %w[local global].include?(type)

        if type == 'local' && !names[name]
          missing = name.delete_prefix(scoped.delete_suffix(local))
          raise "#{diagnostic} export #{local.inspect} composes unknown local export #{missing.inspect}"
        end
        [type, name]
      end
      [scoped, references]
    end
    exports.transform_values { |export| expand_classes(export.fetch('name'), compositions) }
  end

  def expand_classes(name, compositions)
    pending = [['local', name]]
    seen = {}
    until pending.empty?
      reference = pending.pop
      next if seen[reference]

      seen[reference] = true
      type, current = reference
      pending.concat(compositions.fetch(current).reverse) if type == 'local'
    end
    seen.keys.map(&:last).uniq.join(' ')
  end

  def executable
    @executable ||= begin
      root = File.expand_path('..', __dir__)
      packaged = File.join(root, 'libexec', 'lightningcss')
      if File.executable?(packaged)
        packaged
      else
        platform = case RUBY_PLATFORM
                   when /\Aarm64-darwin/ then 'darwin-arm64'
                   when /\Ax86_64-linux/ then 'linux-x64-gnu'
                   else raise 'CSS modules require Apple Silicon macOS or Linux x86_64'
                   end
        native = File.join(root, 'node_modules', "lightningcss-cli-#{platform}", 'lightningcss')
        raise 'Missing Lightning CSS. Run npm ci in the Facet source checkout.' unless File.executable?(native)

        native
      end
    end
  end
end
