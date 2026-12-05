module HomePage
  def self.render(_operations, _params)
    <section class="home">
      <p class="eyebrow">A place for ideas</p>
      <h1>Read and publish<br /> posts.</h1>
      <p class="lead">Read the latest posts, or make space for a story of your own.</p>
      <div class="actions">
        <a class="button" href="/posts">Browse posts <span aria-hidden="true">→</span></a>
        <a class="text_link" href="/posts/mine">Your posts <span aria-hidden="true">↗</span></a>
      </div>
    </section>
  end
end
