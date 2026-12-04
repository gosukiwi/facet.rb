class CreatePostResult
  attr_reader :id, :error

  def initialize(id, error)
    @id = id
    @error = error
  end
end

class PostOperations
  def initialize(posts)
    @posts = posts
  end

  def list_posts
    @posts.all
  end

  def search_posts(query, limit = -1)
    @posts.search(query.strip, limit)
  end

  def find_post(id)
    return nil unless id.match?(/\A[1-9][0-9]{0,17}\z/)

    @posts.find(id.to_i)
  end

  def create_post(title, body)
    title = title.strip
    body = body.strip
    return CreatePostResult.new(0, "Enter a title and body.") if title.empty? || body.empty?
    return CreatePostResult.new(0, "Use at most 120 characters for the title and 4,000 for the body.") if title.length > 120 || body.length > 4_000

    CreatePostResult.new(@posts.insert(title, body), "")
  end
end
