require_relative "../components/account_panel.rbx"
require_relative "../components/author_posts.rbx"
require_relative "../components/post_detail.rbx"

module RootLayout
  def self.render(content)
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Facet.rb Posts</title>
        <script type="module" src="/assets/facet.js"></script>
      </head>
      <body>
        <nav><a href="/account">Author account</a></nav>
        <main>{content}</main>
      </body>
    </html>
  end
end
