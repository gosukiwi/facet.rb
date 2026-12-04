module AccountPanel
  def self.render(author_id)
    if author_id == 0
      <section>
        <h1>Author account</h1>
        <a href="/signup">Create account</a>
        <a href="/login">Sign in</a>
      </section>
    else
      <section>
        <h1>Author account</h1>
        <p>You are signed in as author {author_id}.</p>
        <a href="/posts/mine">Your posts</a>
        <form method="post" action="/logout"><button type="submit">Sign out</button></form>
      </section>
    end
  end
end
