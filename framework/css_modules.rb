require "fileutils"
require "json"
require "open3"

class CSSModules
  Stylesheet = Data.define(:code, :classes)
  private_constant :Stylesheet

  def initialize(root, build)
    @root = root
    @assets = File.join(build, "assets")
    @modules = {}
  end

  def import(source, line, requested)
    unless requested.start_with?("./", "../") && requested.end_with?(".module.css") && !requested.include?("\0")
      raise "#{source}:#{line}: import_css needs a relative path ending in .module.css"
    end

    path = File.expand_path(requested, File.dirname(source))
    unless File.file?(path)
      raise "#{source}:#{line}: cannot find CSS module #{requested.inspect}"
    end

    path = File.realpath(path)
    unless path.start_with?("#{@root}/")
      raise "#{source}:#{line}: CSS module imports must be inside the app directory"
    end

    relative = path.delete_prefix("#{@root}/")
    @modules[relative] ||= compile(relative, "#{source}:#{line}")
  end

  def write_assets
    global = File.join(@root, "assets/global.css")
    if File.file?(global)
      FileUtils.mkdir_p(@assets)
      FileUtils.cp(global, @assets)
    end
    unless @modules.empty?
      FileUtils.mkdir_p(@assets)
      File.write(File.join(@assets, "modules.css"), @modules.values.map(&:code).join("\n"))
    end
    @modules.size
  end

  private

  def compile(relative, location)
    # Lightning CSS hashes the input filename. A relative path keeps selectors
    # stable across checkouts and distinct across files within the app.
    stdout, stderr, status = Open3.capture3(executable, "./#{relative}", "--css-modules", chdir: @root)
    unless status.success?
      raise "#{location}: could not compile CSS module #{relative.inspect}: #{stderr.strip}"
    end
    sheet = JSON.parse(stdout)
    exports = sheet.fetch("exports")
    compositions = exports.values.to_h do |export|
      references = export.fetch("composes").map do |entry|
        type = entry.fetch("type")
        unless %w[local global].include?(type)
          raise "#{location}: CSS module #{relative.inspect} uses composes from another file"
        end
        [type, entry.fetch("name")]
      end
      [export.fetch("name"), references]
    end
    classes = exports.transform_values { |export| expand_classes(export.fetch("name"), compositions) }
    Stylesheet.new(sheet.fetch("code"), classes)
  end

  def expand_classes(name, compositions)
    pending = [["local", name]]
    seen = {}
    until pending.empty?
      reference = pending.pop
      next if seen[reference]

      seen[reference] = true
      type, current = reference
      pending.concat(compositions.fetch(current, []).reverse) if type == "local"
    end
    seen.keys.map(&:last).uniq.join(" ")
  end

  def executable
    @executable ||= begin
      root = File.expand_path("..", __dir__)
      packaged = File.join(root, "libexec", "lightningcss")
      if File.executable?(packaged)
        packaged
      else
        platform = case RUBY_PLATFORM
        when /\Aarm64-darwin/ then "darwin-arm64"
        when /\Ax86_64-linux/ then "linux-x64-gnu"
        else raise "CSS modules require Apple Silicon macOS or Linux x86_64"
        end
        native = File.join(root, "node_modules", "lightningcss-cli-#{platform}", "lightningcss")
        raise "Missing Lightning CSS. Run npm ci in the Facet source checkout." unless File.executable?(native)

        native
      end
    end
  end
end
