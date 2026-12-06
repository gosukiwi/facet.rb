# frozen_string_literal: false

# Represents a post and its publication state.
class Post
  attr_reader :id, :title, :body, :published

  def initialize(id, title, body, author_id, published)
    @id = id
    @title = title
    @body = body
    @author_id = author_id
    @published = published
  end

  def owned_by?(author_id)
    @author_id == author_id
  end
end
