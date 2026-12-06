# frozen_string_literal: false

require_relative '../models/post.shared'

# Persists and retrieves posts.
class PostsRepository
  COLUMNS = 'id, title, body, author_id, published'.freeze

  def initialize(database)
    @db = database
  end

  def published
    @db.execute("SELECT #{COLUMNS} FROM posts WHERE published = 1 ORDER BY id DESC").map { |row| post(row) }
  end

  def search(query, limit)
    literal = query.tr('A-Z', 'a-z').gsub('!', '!!').gsub('%', '!%').gsub('_', '!_')
    sql = "SELECT #{COLUMNS} FROM posts WHERE published = 1 AND lower(title) LIKE $1 ESCAPE '!' ORDER BY id DESC"
    parameters = ["%#{literal}%"]
    if limit >= 0
      sql += ' LIMIT $2'
      parameters << limit.to_s
    end
    @db.execute(sql, parameters).map { |row| post(row) }
  end

  def by_author(author_id)
    @db.execute("SELECT #{COLUMNS} FROM posts WHERE author_id = $1 ORDER BY id DESC", [author_id]).map do |row|
      post(row)
    end
  end

  def find_visible(id, author_id)
    row = @db.execute("SELECT #{COLUMNS} FROM posts WHERE id = $1 AND (published = 1 OR author_id = $2)",
                      [id, author_id]).first
    return nil if row.nil?

    post(row)
  end

  def insert(author_id, title, body)
    row = @db.execute('INSERT INTO posts (author_id, title, body) VALUES ($1, $2, $3) RETURNING id',
                      [author_id, title, body]).first
    row[0].to_i
  end

  def publish(id, author_id)
    row = @db.execute('UPDATE posts SET published = 1 WHERE id = $1 AND author_id = $2 RETURNING id',
                      [id, author_id]).first
    !row.nil?
  end

  def update(id, author_id, title, body)
    row = @db.execute('UPDATE posts SET title = $1, body = $2 WHERE id = $3 AND author_id = $4 RETURNING id',
                      [title, body, id, author_id]).first
    !row.nil?
  end

  def delete(id, author_id)
    row = @db.execute('DELETE FROM posts WHERE id = $1 AND author_id = $2 RETURNING id', [id, author_id]).first
    !row.nil?
  end

  private

  def post(row)
    Post.new(row[0].to_i, row[1].to_s, row[2].to_s, row[3].to_i, row[4].to_i == 1)
  end
end
