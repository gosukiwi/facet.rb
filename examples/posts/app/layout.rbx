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
        <main>{content}</main>
      </body>
    </html>
  end
end
