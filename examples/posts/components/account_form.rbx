module AccountForm
  def self.render(action, label, autocomplete, email, error)
    <section>
      <h1>{label}</h1>
      <p role="alert">{error}</p>
      <form method="post" action={action}>
        <label>Email <input type="email" name="email" autocomplete="email" required="required" value={email} /></label>
        <label>Password <input type="password" name="password" autocomplete={autocomplete} required="required" /></label>
        <button type="submit">{label}</button>
      </form>
    </section>
  end
end
