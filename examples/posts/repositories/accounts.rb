# frozen_string_literal: false

# Persists and retrieves author accounts.
class AccountsRepository
  def initialize(database)
    @db = database
  end

  def credentials(email)
    @db.execute('SELECT id, salt, password_hash FROM authors WHERE email = $1', [email]).first
  end

  def email_for(author_id)
    @db.execute('SELECT email FROM authors WHERE id = $1', [author_id]).first&.first
  end

  def register(email, salt, password_hash)
    id = 0
    if block_given?
      @db.transaction do
        id = insert_author(email, salt, password_hash)
        yield id if id != 0
      end
    else
      id = insert_author(email, salt, password_hash)
    end
    id
  end

  private

  def insert_author(email, salt, password_hash)
    row = @db.execute(
      'INSERT INTO authors (email, salt, password_hash) VALUES ($1, $2, $3) ' \
      'ON CONFLICT(email) DO NOTHING RETURNING id', [
        email, salt, password_hash
      ]
    ).first
    row ? row[0].to_i : 0
  end
end
