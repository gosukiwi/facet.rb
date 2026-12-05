import_css "./post_search.module.css", as: PostSearchStyles

class PostSearch
  def initialize(value = "")
    @query = value
    @suggestions = []
    @message = ""
  end

  def changed(event)
    @query = event.value
    @suggestions = []
    @message = ""
    if @query.strip.empty?
      request.cancel
    else
      request.get("/api/search", query: {"q" => @query}, as: :json, on_response: :received)
    end
  end

  def received(response)
    if response.status == 200
      @suggestions = response.body
    else
      @message = "Suggestions unavailable. Submit the form to search."
    end
  end

  def suggestion(post)
    <li><a href={"/posts/#{post.fetch('id')}"}>{post.fetch("title")}</a></li>
  end

  def render
    links = @suggestions.map { |post| suggestion(post) }
    <form class={PostSearchStyles.field} method="get" action="/posts" role="search">
      <label>Search titles <input type="search" name="q" value={@query} on_input={:changed} /></label>
      <button type="submit">Search</button>
      <p role="status">{@message}</p>
      <ul aria-label="Suggestions" role="list">{links}</ul>
    </form>
  end
end
