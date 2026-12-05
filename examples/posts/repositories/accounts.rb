class AccountsRepository
  def initialize(database)
    @db = database
  end

  def credentials(email)
    @db.get_first_row("SELECT id, salt, password_hash FROM authors WHERE email = $1", [email])
  end

  def register(email, salt, password_hash)
    row = @db.get_first_row("INSERT INTO authors (email, salt, password_hash) VALUES ($1, $2, $3) ON CONFLICT(email) DO NOTHING RETURNING id", [email, salt, password_hash])
    row ? row[0].to_i : 0
  end
end
