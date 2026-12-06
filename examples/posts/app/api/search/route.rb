# frozen_string_literal: false

# Returns search results for posts.
module PostSearchRoute
  def self.get(request)
    query = request.params.fetch('q', '').to_s
    matches = request.operations.posts.search_posts(query, 10).map do |post|
      { 'id' => post.id, 'title' => post.title }
    end
    Response.json(matches).no_store
  end
end
