class PostResult
  attr_reader :id, :status, :error, :field, :field_error, :errors

  def initialize(id, status, error = "", field = "", field_error = "", errors = {})
    @id = id
    @status = status
    @error = error
    @field = field
    @field_error = field_error
    @errors = errors
  end
end

class PostOperations
  def initialize(posts)
    @posts = posts
  end

  def list_posts
    @posts.published
  end

  def search_posts(query, limit = -1)
    @posts.search(query.strip, limit)
  end

  def author_posts(author_id)
    return [] if author_id <= 0

    @posts.by_author(author_id)
  end

  def find_post(id, author_id)
    return nil unless id.match?(/\A[1-9][0-9]{0,17}\z/)

    @posts.find_visible(id.to_i, author_id)
  end

  def create_draft(author_id, title, body)
    return PostResult.new(0, 401, "Sign in to create a draft.") if author_id <= 0

    title = title.strip
    body = body.strip
    field, error, field_error, errors = validation_error(title, body)
    return PostResult.new(0, 422, error, field, field_error, errors) unless error.empty?

    PostResult.new(@posts.insert(author_id, title, body), 201)
  end

  def change_post(id, author_id, action, title, body)
    post = find_post(id, author_id)
    return PostResult.new(0, 404, "Not found") if post.nil? || !post.owned_by?(author_id)

    changed = case action
    when "publish"
      @posts.publish(post.id, author_id)
    when "edit"
      title = title.strip
      body = body.strip
      field, error, field_error, errors = validation_error(title, body)
      return PostResult.new(post.id, 422, error, field, field_error, errors) unless error.empty?

      @posts.update(post.id, author_id, title, body)
    when "delete"
      @posts.delete(post.id, author_id)
    else
      return PostResult.new(post.id, 422, "Choose publish, edit or delete.")
    end
    return PostResult.new(0, 404, "Not found") unless changed

    PostResult.new(post.id, 200)
  end

  private

  def validation_error(title, body)
    errors = {}
    errors["title"] = ["Enter a title."] if title.empty?
    errors["title"] = ["Use at most 120 characters for the title."] if title.length > 120
    errors["body"] = ["Enter a body."] if body.empty?
    errors["body"] = ["Use at most 4,000 characters for the body."] if body.length > 4_000
    return ["", "", "", errors] if errors.empty?

    missing = "Enter a title and body."
    too_long = "Use at most 120 characters for the title and 4,000 for the body."
    aggregate = title.empty? || body.empty? ? missing : too_long
    field = errors.key?("title") ? "title" : "body"
    field_error = (field == "title" ? title.empty? : body.empty?) ? missing : too_long
    [field, aggregate, field_error, errors]
  end
end
