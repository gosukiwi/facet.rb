require "sqlite3"

class Post
  attr_reader :id, :title, :body

  def initialize(id, title, body)
    @id = id
    @title = title
    @body = body
  end
end

class PostsRepository
  def initialize(path)
    @db = SQLite3::Database.new(path)
    @db.execute("CREATE TABLE IF NOT EXISTS posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL)")
  end

  def all
    @db.execute("SELECT id, title, body FROM posts ORDER BY id DESC").map do |row|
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
