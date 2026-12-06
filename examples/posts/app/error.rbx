module ErrorView
  def self.render
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Something went wrong | Facet.rb Posts</title>
        <link rel="stylesheet" href={Facet.asset_path("global.css")} />
      </head>
      <body>
        <header class="site_header">
          <nav class="nav" aria-label="Main navigation">
            <a class="brand" href={Facet.path("/")}>Facet<span> / </span>Posts</a>
          </nav>
        </header>
        <main class="site_main">
          <p class="eyebrow">Server error</p>
          <h1>Something went wrong.</h1>
          <p class="lead">Please try again in a moment.</p>
          <a class="button" href={Facet.path("/posts")}>Browse posts</a>
        </main>
      </body>
    </html>
  end
end
