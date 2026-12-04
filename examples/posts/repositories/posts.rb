require_relative "../models/post.shared"

class PostsRepository
  COLUMNS = "id, title, body, author_id, published"

  def initialize(database)
    @db = database
  end

  def published
    @db.execute("SELECT #{COLUMNS} FROM posts WHERE published = 1 ORDER BY id DESC").map { |row| post(row) }
  end

  def search(query, limit)
    @db.execute("SELECT #{COLUMNS} FROM posts WHERE published = 1 AND instr(lower(title), lower(?)) > 0 ORDER BY id DESC LIMIT ?", [query, limit]).map { |row| post(row) }
  end

  def by_author(author_id)
    @db.execute("SELECT #{COLUMNS} FROM posts WHERE author_id = ? ORDER BY id DESC", [author_id]).map { |row| post(row) }
  end

  def find_visible(id, author_id)
    row = @db.get_first_row("SELECT #{COLUMNS} FROM posts WHERE id = ? AND (published = 1 OR author_id = ?)", [id, author_id])
    return nil if row.nil?

    post(row)
  end

  def insert(author_id, title, body)
    @db.execute("INSERT INTO posts (author_id, title, body) VALUES (?, ?, ?)", [author_id, title, body])
    @db.last_insert_row_id
  end

  def publish(id, author_id)
    @db.execute("UPDATE posts SET published = 1 WHERE id = ? AND author_id = ?", [id, author_id])
    @db.changes > 0
  end

  def update(id, author_id, title, body)
    @db.execute("UPDATE posts SET title = ?, body = ? WHERE id = ? AND author_id = ?", [title, body, id, author_id])
    @db.changes > 0
  end

  def delete(id, author_id)
    @db.execute("DELETE FROM posts WHERE id = ? AND author_id = ?", [id, author_id])
    @db.changes > 0
  end

  private

  def post(row)
    Post.new(row[0].to_i, row[1].to_s, row[2].to_s, row[3].to_i, row[4].to_i == 1)
  end
end
