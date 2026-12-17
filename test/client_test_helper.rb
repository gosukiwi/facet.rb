# frozen_string_literal: true

require "minitest/autorun"
require "cgi"
require "json"
require "open3"
require "tmpdir"
require_relative "../framework/rbx"
require_relative "../framework/build/client"
require_relative "../framework/browser/client_request"

module FacetClientTestHelper
  CLIENT_PROPS = /\bdata-ruby-props="([^"]+)"/

  private

  def client_props(markup)
    CGI.unescapeHTML(markup[CLIENT_PROPS, 1])
  end

  def browser_mount_props(root, children)
    bridge = File.expand_path("../framework/browser/client_tree.mjs", __dir__)
    script = <<~JS
      import { mountProps } from #{bridge.to_json};
      const [dataset, children] = JSON.parse(process.argv[1]);
      const roots = [{ dataset }];
      for (const rubyMount of children) roots.push({ dataset: { rubyMount }, parentElement: roots.at(-1) });
      console.log(JSON.stringify(roots.map(mountProps)));
    JS
    output, status = Open3.capture2e("node", "--input-type=module", "-e", script, JSON.generate([root, children]))
    assert status.success?, output
    JSON.parse(output)
  end

  def run_client(descriptor, script)
    Dir.mktmpdir("facet-client") do |directory|
      entry = File.join(directory, "entry.rb")
      Facet::BuildClient.write(descriptor, entry)

      output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), "-rjson", "-r", entry, "-e", script)
      assert status.success?, output
      JSON.parse(output)
    end
  end
end
