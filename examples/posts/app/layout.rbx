require_relative "../components/account_panel.rbx"
require_relative "../components/author_posts.rbx"
require_relative "../components/post_detail.rbx"

module RootLayout
  def self.render(content, _request)
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Facet.rb Posts</title>
        <link rel="stylesheet" href="/assets/global.css" />
        <link rel="stylesheet" href="/assets/modules.css" />
        <JavaScriptImportMap />
        <script type="module" src="/assets/facet.js"></script>
      </head>
      <body>
        <header class="site_header">
          <nav class="nav" aria-label="Main navigation">
            <a class="brand" href="/">Facet<span> / </span>Posts</a>
            <div class="nav_links">
              <a href="/posts">Browse posts</a>
              <a href="/posts/mine">Your posts</a>
              <a href="/account">Author account</a>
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
end
