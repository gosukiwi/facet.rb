module HomePage
  def self.render(_request)
    <section class="home">
      <p class="eyebrow">A place for ideas</p>
      <h1>Read and publish<br /> posts.</h1>
      <p class="lead">Read the latest posts, or make space for a story of your own.</p>
      <div class="actions">
        <a class="button" href={Facet.path("/posts")}>Browse posts <span aria-hidden="true">→</span></a>
        <a class="text_link" href={Facet.path("/posts/mine")}>Your posts <span aria-hidden="true">↗</span></a>
      </div>
    </section>
  end
end
