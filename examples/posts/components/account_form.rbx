module AccountForm
  def self.render(action:, label:, autocomplete:, email:, error:)
    <section class="form_page">
      <p class="eyebrow">Author account</p>
      <h1>{label}</h1>
      <p class="intro">Your space to write and manage posts.</p>
      <p class="error" role="alert">{error}</p>
      <form class="stack" method="post" action={action}>
        <label>Email <input type="email" name="email" autocomplete="email" required="required" value={email} /></label>
        <label>Password <input type="password" name="password" autocomplete={autocomplete} required="required" /></label>
        <button type="submit">{label}</button>
      </form>
    </section>
  end
end
