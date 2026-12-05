require "json"

class PostsSessionStore
  def initialize(database)
    @db = database
  end

  def load(digest)
    row = @db.get_first_row("SELECT data, expires_at FROM sessions WHERE token_hash = $1", [digest])
    row && {"data" => JSON.parse(row[0]), "expires_at" => row[1].to_i}
  end

  def replace(old_digest, new_digest, data, expires_at)
    @db.transaction do
      delete(old_digest) if old_digest
      @db.execute("DELETE FROM sessions WHERE expires_at <= $1", [Time.now.to_i])
      @db.execute("INSERT INTO sessions (token_hash, data, expires_at) VALUES ($1, $2, $3)", [new_digest, JSON.generate(data), expires_at])
    end
  end

  def update_if_active(digest, changes, now)
    loop do
      row = @db.get_first_row("SELECT data, expires_at FROM sessions WHERE token_hash = $1 AND expires_at > $2", [digest, now])
      return unless row
      data = JSON.parse(row[0])
      changes.each { |key, (present, value)| present ? data[key] = value : data.delete(key) }
      updated = @db.get_first_row("UPDATE sessions SET data = $1 WHERE token_hash = $2 AND data = $3 AND expires_at = $4 AND expires_at > $5 RETURNING token_hash", [JSON.generate(data), digest, row[0], row[1], now])
      return if updated
    end
  end

  def delete(digest)
    @db.execute("DELETE FROM sessions WHERE token_hash = $1", [digest])
  end
end
