# frozen_string_literal: true

# Returns search results for posts.
module PostSearchRoute
  def self.get(request)
    query = request.params.fetch('q', '').to_s
    matches = request.operations.posts.search_posts(query, 10).map do |post|
      { 'id' => post.id, 'title' => post.title, 'path' => Facet.path('/posts/[id]', params: { id: post.id }) }
    end
    Response.json(matches).no_store
  end
end
