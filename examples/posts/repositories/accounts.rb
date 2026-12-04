class AccountsRepository
  def initialize(database)
    @db = database
  end

  def credentials(email)
    @db.get_first_row("SELECT id, salt, password_hash FROM authors WHERE email = ?", [email])
  end

  def register(email, salt, password_hash, token_hash, previous_hash, expires_at, now)
    id = 0
    @db.transaction do
      @db.execute("INSERT INTO authors (email, salt, password_hash) VALUES (?, ?, ?) ON CONFLICT(email) DO NOTHING", [email, salt, password_hash])
      if @db.changes > 0
        id = @db.last_insert_row_id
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
    row = @db.get_first_row("SELECT author_id FROM sessions WHERE token_hash = ? AND expires_at > ?", [token_hash, now])
    row.nil? ? 0 : row[0].to_i
  end

  def revoke(token_hash)
    @db.execute("DELETE FROM sessions WHERE token_hash = ?", [token_hash])
  end

  private

  def replace_session(id, token_hash, previous_hash, expires_at, now)
    revoke(previous_hash)
    @db.execute("DELETE FROM sessions WHERE expires_at <= ?", [now])
    @db.execute("INSERT INTO sessions (author_id, token_hash, expires_at) VALUES (?, ?, ?)", [id, token_hash, expires_at])
  end
end
