class AccountsRepository
  def initialize(database)
    @db = database
  end

  def credentials(email)
    @db.get_first_row("SELECT id, salt, password_hash FROM authors WHERE email = $1", [email])
  end

  def register(email, salt, password_hash, token_hash, previous_hash, expires_at, now)
    id = 0
    @db.transaction do
      row = @db.get_first_row("INSERT INTO authors (email, salt, password_hash) VALUES ($1, $2, $3) ON CONFLICT(email) DO NOTHING RETURNING id", [email, salt, password_hash])
      unless row.nil?
        id = row[0].to_i
        replace_session(id, token_hash, previous_hash, expires_at, now)
      end
    end
    id
  end

  def rotate(id, token_hash, previous_hash, expires_at, now)
    @db.transaction do
      replace_session(id, token_hash, previous_hash, expires_at, now)
    end
  end

  def author_id(token_hash, now)
    row = @db.get_first_row("SELECT author_id FROM sessions WHERE token_hash = $1 AND expires_at > $2", [token_hash, now])
    row.nil? ? 0 : row[0].to_i
  end

  def revoke(token_hash)
    @db.execute("DELETE FROM sessions WHERE token_hash = $1", [token_hash])
  end

  private

  def replace_session(id, token_hash, previous_hash, expires_at, now)
    revoke(previous_hash)
    @db.execute("DELETE FROM sessions WHERE expires_at <= $1", [now])
    @db.execute("INSERT INTO sessions (author_id, token_hash, expires_at) VALUES ($1, $2, $3)", [id, token_hash, expires_at])
  end
end
