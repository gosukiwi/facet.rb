module NotFoundView
  def self.render
    <section>
      <h1>Page not found</h1>
      <p>We couldn't find that page.</p>
      <a href={Facet.path("/posts")}>Browse posts</a>
    </section>
  end
end
