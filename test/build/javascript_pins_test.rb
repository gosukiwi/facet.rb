require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"
require_relative "../../framework/javascript_pins"

class JavaScriptPinsTest < Minitest::Test
  def test_pin_cli_dispatches_five_arguments_and_validates_path_offline
    Dir.mktmpdir do |app|
      cli = File.expand_path("../../bin/facet", __dir__)
      output, status = Open3.capture2e(cli, "js", "pin", "sample", "1.2.3", "--path", "../module.js", chdir: app)

      refute status.success?
      assert_includes output, 'Expected a package-relative .js or .mjs path, got "../module.js"'
      refute_path_exists File.join(app, "config/javascript.json")
    end
  end

  def test_unpin_cli_reports_an_unknown_package
    Dir.mktmpdir do |app|
      cli = File.expand_path("../../bin/facet", __dir__)
      output, status = Open3.capture2e(cli, "js", "unpin", "sample", chdir: app)
      refute status.success?
      assert_includes output, 'No JavaScript pin for "sample"'
      refute_path_exists File.join(app, "config/javascript.json")
    end
  end

  def test_pin_updates_resolved_bytes_and_unpins_without_network
    Dir.mktmpdir do |app|
      version = "1.2.3"
      requests = []
      pins = Facet::JavaScriptPins.new(app, fetch: lambda do |url|
        requests << url
        url.start_with?("https://data.") ? JSON.generate("version" => version) : "export default 42;"
      end)
      config = File.join(app, "config/javascript.json")

      pins.pin("@sample/module", "^1.2.0", "./dist/module.mjs")
      assert_equal [
        "https://data.jsdelivr.com/v1/packages/npm/%40sample%2Fmodule/resolved?specifier=%5E1.2.0",
        "https://cdn.jsdelivr.net/npm/@sample/module@1.2.3/dist/module.mjs"
      ], requests
      assert_equal({"requested" => "^1.2.0", "path" => "dist/module.mjs", "version" => "1.2.3",
                    "url" => requests.last, "integrity" => "sha384-J1XHFv53L+ww3YMaWzDHN989aQ33N6C5ixpUXZFb5R6MIekTJdgPziWCHXksIRoo"},
                   JSON.parse(File.read(config)).fetch("pins").fetch("@sample/module"))

      version = "1.4.0"
      pins.update("@sample/module")
      assert_equal requests[0], requests[2]
      assert_equal "https://cdn.jsdelivr.net/npm/@sample/module@1.4.0/dist/module.mjs", requests[3]
      assert_equal "1.4.0", JSON.parse(File.read(config)).fetch("pins").fetch("@sample/module").fetch("version")

      pins.unpin("@sample/module")
      assert_equal 4, requests.length
      assert_empty JSON.parse(File.read(config)).fetch("pins")
    end
  end

  def test_preserves_tabs_in_an_npm_comparator_range
    Dir.mktmpdir do |app|
      requests = []
      pins = Facet::JavaScriptPins.new(app, fetch: lambda do |url|
        requests << url
        url.start_with?("https://data.") ? '{"version":"1.2.3"}' : "export {};"
      end)

      pin = pins.pin("sample", ">=1.0.0\t<2.0.0", "main.js")
      assert_equal ">=1.0.0\t<2.0.0", pin.fetch("requested")
      assert_equal "https://data.jsdelivr.com/v1/packages/npm/sample/resolved?specifier=%3E%3D1.0.0%09%3C2.0.0", requests.first
    end
  end

  def test_resolution_and_download_failures_preserve_an_existing_pin
    Dir.mktmpdir do |app|
      failure = nil
      pins = Facet::JavaScriptPins.new(app, fetch: lambda do |url|
        if url.start_with?("https://data.")
          JSON.generate("version" => failure == :resolution ? "../invalid" : "1.0.0")
        else
          raise "download failed" if failure == :download

          "export {};"
        end
      end)
      config = File.join(app, "config/javascript.json")
      pins.pin("sample", "1.0.0", "main.js")
      original = File.binread(config)

      failure = :resolution
      assert_match(/version/, assert_raises(ArgumentError) { pins.update("sample") }.message)
      assert_equal original, File.binread(config)

      failure = :download
      assert_raises(RuntimeError) { pins.pin("sample", "^1.0.0", "other.js") }
      assert_equal original, File.binread(config)
      assert_equal ["javascript.json"], Dir.children(File.dirname(config))
    end
  end

  def test_rejects_invalid_package_version_and_path_before_fetching
    Dir.mktmpdir do |app|
      pins = Facet::JavaScriptPins.new(app, fetch: ->(_url) { flunk "Unexpected network access" })

      [
        ["@sample/../module", "^1.0", "main.js"],
        ["sample", "latest", "main.js"],
        ["sample", "1.2.3\n", "main.js"],
        ["sample", "https://example.test/pkg", "main.js"],
        ["sample", "1.2.3", "dist/../main.js"],
        ["sample", "1.2.3", "/main.js"],
        ["sample", "1.2.3", "main.js?query"],
        ["sample", "1.2.3", "main.css"]
      ].each do |arguments|
        assert_raises(ArgumentError) { pins.pin(*arguments) }
      end
      refute_path_exists File.join(app, "config", "javascript.json")
    end
  end
end
