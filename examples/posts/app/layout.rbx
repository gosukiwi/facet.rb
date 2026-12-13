require_relative "../components/author_posts.rbx"

module RootLayout
  def self.render(content, _request, metadata: {})
    title = metadata.fetch("title", "Facet.rb Posts")
    description = metadata["description"]
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{title}</title>
        <.DescriptionMeta description={description} />
        <.OgTitleMeta title={metadata["title"]} />
        <.OgDescriptionMeta description={description} />
        <link rel="stylesheet" href={Facet.asset_path("global.css")} />
        <link rel="stylesheet" href={Facet.asset_path("modules.css")} />
        <JavaScriptImportMap />
        <script type="module" src={Facet.asset_path("facet.js")}></script>
      </head>
      <body>
        <header class="site_header">
          <nav class="nav" aria-label="Main navigation">
            <a class="brand" href={Facet.path("/")}>Facet<span> / </span>Posts</a>
            <div class="nav_links">
              <a href={Facet.path("/posts")}>Browse posts</a>
              <a href={Facet.path("/posts/mine")}>Your posts</a>
              <a href={Facet.path("/account")}>Author account</a>
            </div>
          </nav>
        </header>
        <main class="site_main">{content}</main>
        <footer class="site_footer">
          <span>Facet.rb Posts</span>
        </footer>
      </body>
    </html>
  end

  def self.description_meta(description:)
    return unless description
    <meta name="description" content={description} />
  end

  def self.og_title_meta(title:)
    return unless title
    <meta property="og:title" content={title} />
  end

  def self.og_description_meta(description:)
    return unless description
    <meta property="og:description" content={description} />
  end
end
