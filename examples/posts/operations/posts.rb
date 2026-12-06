# frozen_string_literal: true

# Describes the result of a post operation.
class PostResult
  attr_reader :id, :status, :error, :errors

  def initialize(id, status, error = '', errors = {})
    @id = id
    @status = status
    @error = error
    @errors = errors
  end
end

# Creates and changes posts for an author.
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
    return PostResult.new(0, 401, 'Sign in to create a draft.') if author_id <= 0

    title = title.strip
    body = body.strip
    error, errors = validation_error(title, body)
    return PostResult.new(0, 422, error, errors) unless errors.empty?

    PostResult.new(@posts.insert(author_id, title, body), 201)
  end

  def change_post(id, author_id, action, title, body)
    post = find_post(id, author_id)
    return PostResult.new(0, 404, 'Not found') if post.nil? || !post.owned_by?(author_id)

    post_id = post.id
    case action
    when 'publish' then change_result(post_id, @posts.publish(post_id, author_id))
    when 'edit' then edit_post(post_id, author_id, title, body)
    when 'delete' then change_result(post_id, @posts.delete(post_id, author_id))
    else PostResult.new(post_id, 422, 'Choose publish, edit or delete.')
    end
  end

  private

  def edit_post(id, author_id, title, body)
    title = title.strip
    body = body.strip
    error, errors = validation_error(title, body)
    return PostResult.new(id, 422, error, errors) unless errors.empty?

    change_result(id, @posts.update(id, author_id, title, body))
  end

  def change_result(id, changed)
    changed ? PostResult.new(id, 200) : PostResult.new(0, 404, 'Not found')
  end

  def validation_error(title, body)
    errors = {}
    title_error = validate_title(title)
    body_error = validate_body(body)
    errors['title'] = [title_error] if title_error
    errors['body'] = [body_error] if body_error
    [validation_summary(title, body, errors), errors]
  end

  def validate_title(title)
    return 'Enter a title.' if title.empty?

    'Use at most 120 characters for the title.' if title.length > 120
  end

  def validate_body(body)
    return 'Enter a body.' if body.empty?

    'Use at most 4,000 characters for the body.' if body.length > 4_000
  end

  def validation_summary(title, body, errors)
    return '' if errors.empty?
    return 'Enter a title and body.' if title.empty? || body.empty?

    'Use at most 120 characters for the title and 4,000 for the body.'
  end
end
