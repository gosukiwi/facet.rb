class PublishPost
  def initialize(value)
    @path = value.fetch("path")
    @publish_url = value.fetch("publish_url")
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
    request.post(@publish_url, fields: {"action" => "publish"}, on_response: :published)
  end

  def published(response)
    @pending = false
    if response.status == 200
      response.navigate(@path)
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
    <form method="post" action={@path}>
      <p class="error" role="alert">{@error}</p>
      {button}
    </form>
  end
end
