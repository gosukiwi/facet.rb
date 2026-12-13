#!/usr/bin/env ruby
# frozen_string_literal: true

require "cgi"
require "erb"
require "fileutils"
require "json"
require "kramdown"
require "kramdown-parser-gfm"
require "optparse"
require "rouge"

ROOT = File.expand_path("..", __dir__)
SITE_DIR = __dir__
DIST_DIR = File.join(SITE_DIR, "dist")
GITHUB_BLOB_BASE = "https://github.com/gosukiwi/facet.rb/blob/main"

base_path = ""
OptionParser.new do |opts|
  opts.on("--base-path PATH", "URL base path (e.g. /facet.rb)") { |v| base_path = v.sub(%r{/+\z}, "") }
end.parse!

SIDEBAR_GROUPS = [
  {
    title: "Introduction",
    items: [
      { slug: "index", title: "Overview", source: "docs/guide/README.md", url: "/guide/" },
      { slug: "getting-started", title: "Getting started", source: "docs/guide/getting-started.md", url: "/guide/getting-started/" },
      { slug: "app-architecture", title: "App architecture", source: "docs/guide/app-architecture.md", url: "/guide/app-architecture/" }
    ]
  },
  {
    title: "Build an app",
    items: [
      { slug: "routing", title: "Routing and HTTP", source: "docs/guide/routing.md", url: "/guide/routing/" },
      { slug: "views-and-browser", title: "Views and components", source: "docs/guide/views-and-browser.md", url: "/guide/views-and-browser/" },
      { slug: "operations", title: "Operations", source: "docs/guide/operations.md", url: "/guide/operations/" },
      { slug: "repositories", title: "Repositories", source: "docs/guide/repositories.md", url: "/guide/repositories/" },
      { slug: "data-and-migrations", title: "Data and migrations", source: "docs/guide/data-and-migrations.md", url: "/guide/data-and-migrations/" }
    ]
  },
  {
    title: "Feature guides",
    items: [
      { slug: "sessions-and-security", title: "Sessions and security", source: "docs/guide/sessions-and-security.md", url: "/guide/sessions-and-security/" },
      { slug: "oauth", title: "OAuth", source: "docs/guide/oauth.md", url: "/guide/oauth/" },
      { slug: "cache", title: "Cache", source: "docs/guide/cache.md", url: "/guide/cache/" },
      { slug: "jobs", title: "Background jobs", source: "docs/guide/jobs.md", url: "/guide/jobs/" },
      { slug: "mail", title: "Mail", source: "docs/guide/mail.md", url: "/guide/mail/" }
    ]
  },
  {
    title: "Run an app",
    items: [
      { slug: "testing-and-deploy", title: "Testing and deployment", source: "docs/guide/testing-and-deploy.md", url: "/guide/testing-and-deploy/" },
      { slug: "reporting", title: "Reporting", source: "docs/guide/reporting.md", url: "/guide/reporting/" }
    ]
  },
  {
    title: "Reference",
    items: [
      { slug: "cli-and-env", title: "CLI and environment", source: "docs/guide/cli-and-env.md", url: "/guide/cli-and-env/" },
      { slug: "glossary", title: "Glossary", source: "GLOSSARY.md", url: "/guide/glossary/" }
    ]
  }
].freeze

def h(text)
  CGI.escapeHTML(text.to_s)
end

def render_template(name, locals)
  path = File.join(SITE_DIR, "templates", "#{name}.html.erb")
  template = ERB.new(File.read(path, encoding: "UTF-8"), trim_mode: "-")
  b = binding
  locals.each { |k, v| b.local_variable_set(k, v) }
  template.result(b)
end

def rewrite_href(href, source_path, base_path)
  return href if href.start_with?("http://", "https://", "mailto:", "#")

  path, anchor = href.split("#", 2)
  suffix = anchor ? "##{anchor}" : ""

  if source_path == "GLOSSARY.md"
    return "#{base_path}/guide/#{suffix}" if path == "docs/guide/README.md"
    return "#{GITHUB_BLOB_BASE}/#{path}#{suffix}"
  end

  case path
  when "README.md"
    "#{base_path}/guide/#{suffix}"
  when /\A([a-z0-9-]+)\.md\z/
    "#{base_path}/guide/#{Regexp.last_match(1)}/#{suffix}"
  when "../../GLOSSARY.md"
    "#{base_path}/guide/glossary/#{suffix}"
  when %r{\A\.\./internals/(.+)\z}
    "#{GITHUB_BLOB_BASE}/docs/internals/#{Regexp.last_match(1)}#{suffix}"
  when %r{\A\.\./\.\./(.+)\z}
    "#{GITHUB_BLOB_BASE}/#{Regexp.last_match(1)}#{suffix}"
  else
    href
  end
end

def preprocess_markdown(markdown)
  markdown.gsub(/^```rbx\b/, "```ruby")
end

def extract_toc_and_rewrite_links(html, source_path, base_path)
  toc = []
  doc_title = nil

  rewritten = html.gsub(/href="([^"]+)"/) do
    %(href="#{h(rewrite_href(CGI.unescapeHTML(Regexp.last_match(1)), source_path, base_path))}")
  end

  rewritten.scan(%r{<h([123])(?:\s+id="([^"]*)")?[^>]*>(.*?)</h\1>}m) do |level, id, inner|
    text = CGI.unescapeHTML(inner.gsub(/<[^>]+>/, "")).strip
    if level == "1" && doc_title.nil?
      doc_title = text
    elsif %w[2 3].include?(level) && id && !id.empty?
      toc << { level: level.to_i, id: id, text: text }
    end
  end

  [rewritten, toc, doc_title]
end

FileUtils.rm_rf(DIST_DIR)
FileUtils.mkdir_p(File.join(DIST_DIR, "assets"))
FileUtils.cp(File.join(SITE_DIR, "assets", "style.css"), File.join(DIST_DIR, "assets", "style.css"))
FileUtils.cp(File.join(SITE_DIR, "assets", "app.js"), File.join(DIST_DIR, "assets", "app.js"))
File.write(File.join(DIST_DIR, ".nojekyll"), "")

# Render Homepage
home_body = render_template("home", { base_path: base_path })
home_html = render_template("layout", {
  base_path: base_path,
  page_title: "Facet.rb | Ruby on the server and in the browser",
  page_description: "Spinel compiles your Facet app into a native HTTP server with Ruby WebAssembly browser components.",
  active_nav: :home,
  show_menu_toggle: false,
  body_html: home_body
})
File.write(File.join(DIST_DIR, "index.html"), home_html)

# Render Guide pages
flat_pages = SIDEBAR_GROUPS.flat_map { |g| g[:items] }
search_index = []

flat_pages.each_with_index do |page, idx|
  raw_md = File.read(File.join(ROOT, page[:source]), encoding: "UTF-8")
  html = Kramdown::Document.new(
    preprocess_markdown(raw_md),
    input: "GFM",
    syntax_highlighter: "rouge",
    auto_ids: true,
    hard_wrap: false
  ).to_html

  content_html, toc, doc_title = extract_toc_and_rewrite_links(html, page[:source], base_path)
  title = doc_title || page[:title]
  prev_page = idx.positive? ? flat_pages[idx - 1] : nil
  next_page = idx + 1 < flat_pages.length ? flat_pages[idx + 1] : nil

  search_index << {
    title: title,
    section: "Guide",
    url: "#{base_path}#{page[:url]}"
  }
  toc.each do |heading|
    search_index << {
      title: heading[:text],
      section: title,
      url: "#{base_path}#{page[:url]}##{heading[:id]}"
    }
  end

  doc_body = render_template("doc", {
    base_path: base_path,
    sidebar_groups: SIDEBAR_GROUPS,
    current_slug: page[:slug],
    content_html: content_html,
    toc: toc,
    prev_page: prev_page,
    next_page: next_page
  })

  full_html = render_template("layout", {
    base_path: base_path,
    page_title: "#{title} | Facet.rb",
    page_description: "#{title} documentation for Facet.rb.",
    active_nav: page[:slug] == "cli-and-env" ? :cli : :guide,
    show_menu_toggle: true,
    body_html: doc_body
  })

  out_dir = if page[:slug] == "index"
              File.join(DIST_DIR, "guide")
            else
              File.join(DIST_DIR, "guide", page[:slug])
            end
  FileUtils.mkdir_p(out_dir)
  File.write(File.join(out_dir, "index.html"), full_html)
end

File.write(File.join(DIST_DIR, "search-index.json"), JSON.generate(search_index))
puts "Built #{flat_pages.length + 1} pages into #{DIST_DIR} (base_path=#{base_path.inspect})"
