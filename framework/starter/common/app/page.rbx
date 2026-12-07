module HomePage
  def self.render(request)
    ready = request.operations.notes.ready?
    status = ready ? "#{DATABASE_LABEL} connected" : "Database unavailable"
    <section class="welcome">
      <h1>Welcome to Facet!</h1>
      <p class="lead welcome-intro">This starter includes a notes demo that shows how routes, views, and database operations work together.</p>
      <div class="welcome-actions">
        <a class="button" href={Facet.path("/notes")}>Open notes →</a>
        <p class="status">{status}</p>
      </div>
      <div class="welcome-guide">
        <section>
          <h2>Next steps</h2>
          <ol>
            <li>Follow <code>DATABASE.md</code> to set up your database and apply the notes migration.</li>
            <li>Open Notes to create, edit, and delete a note.</li>
            <li>Edit <code>app/page.rbx</code> to make this page your own.</li>
          </ol>
        </section>
        <section>
          <h2>Commands</h2>
          <dl>
            <dt><code>facet dev</code></dt>
            <dd>Start the development server.</dd>
            <dt><code>facet build</code></dt>
            <dd>Compile the app and its assets.</dd>
            <dt><code>facet migrate</code></dt>
            <dd>Apply database migrations.</dd>
            <dt><code>facet lint</code> and <code>facet format</code></dt>
            <dd>Check Ruby and fix its layout.</dd>
          </dl>
        </section>
      </div>
    </section>
  end
end
