require_relative "../models/post.shared"

class PostsRepository
  def initialize(database)
    @db = database
  end

  def all
    @db.execute("SELECT id, title, body FROM posts ORDER BY id DESC").map do |row|
      Post.new(row[0].to_i, row[1].to_s, row[2].to_s)
    end
  end

  def search(query, limit)
    @db.execute("SELECT id, title, body FROM posts WHERE instr(lower(title), lower(?)) > 0 ORDER BY id DESC LIMIT ?", [query, limit]).map do |row|
      Post.new(row[0].to_i, row[1].to_s, row[2].to_s)
    end
  end

  def find(id)
    row = @db.get_first_row("SELECT id, title, body FROM posts WHERE id = ?", [id])
    return nil if row.nil?

    Post.new(row[0].to_i, row[1].to_s, row[2].to_s)
  end

  def insert(title, body)
    @db.execute("INSERT INTO posts (title, body) VALUES (?, ?)", [title, body])
    @db.last_insert_row_id
  end
end
