class PublishPost
  def initialize(id)
    @id = id
    @mounted = false
    @pending = false
    @error = ""
  end

  def mounted
    @mounted = true
  end

  def publish
    return if @pending

    @pending = true
    @error = ""
    request.post("/api/posts/#{@id}", fields: {"action" => "publish"}, on_response: :published)
  end

  def published(response)
    @pending = false
    if response.status == 200
      response.navigate("/posts/#{@id}")
    elsif response.status == 0
      @error = "Could not publish the post. Please try again."
    elsif response.body.is_a?(Hash)
      @error = response.body.fetch("error", "Could not publish the post.").to_s
    else
      @error = "Could not publish the post."
    end
  end

  def native_button
    <button class="button_secondary" name="action" value="publish" type="submit">Publish post</button>
  end

  def client_button
    <button class="button_secondary" name="action" value="publish" type="button" on_click={:publish} disabled={@pending}>Publish post</button>
  end

  def render
    button = @mounted ? client_button : native_button
    <form method="post" action={"/posts/#{@id}"}>
      <p class="error" role="alert">{@error}</p>
      {button}
    </form>
  end
end
