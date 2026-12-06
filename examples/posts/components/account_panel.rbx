module AccountPanel
  def self.render(author_id:)
    if author_id == 0
      <section class="form_page">
        <p class="eyebrow">For authors</p>
        <h1>Author account</h1>
        <p class="intro">Sign in to write and manage your posts.</p>
        <div class="actions">
          <a class="button" href={Facet.path("/signup")}>Create account</a>
          <a class="text_link" href={Facet.path("/login")}>Sign in →</a>
        </div>
      </section>
    else
      <section class="form_page">
        <p class="eyebrow">For authors</p>
        <h1>Author account</h1>
        <p class="intro">You are signed in as author {author_id}.</p>
        <div class="actions">
          <a class="button" href={Facet.path("/posts/mine")}>Your posts</a>
          <form method="post" action={Facet.path("/logout")}><button class="button_secondary" type="submit">Sign out</button></form>
        </div>
      </section>
    end
  end
end
