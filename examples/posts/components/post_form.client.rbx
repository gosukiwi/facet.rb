import_css "./post_form.module.css", as: PostFormStyles

class PostForm
  def initialize(value = {})
    @title = value.fetch("title", "").gsub("\r", "").gsub("\n", "")
    @body = value.fetch("body", "").gsub("\r\n", "\n").gsub("\r", "\n")
    @submission_error = nil
  end

  def change_title(event)
    @title = event.value
  end

  def change_body(event)
    @body = event.value
  end

  def count_label(text)
    count = text.length
    "#{count} #{count == 1 ? 'character' : 'characters'}"
  end

  def submitted(response)
    if response.status == 201
      response.navigate("/posts/#{response.body.fetch('id')}")
    elsif response.status == 422
      @submission_error = response.body.fetch("error").to_s
      field = response.body.fetch("field").to_s
      ref(:title).focus if field == "title"
      ref(:body).focus if field == "body"
    else
      @submission_error = "Could not submit the post."
    end
  end

  def render(error: "")
    message = @submission_error || error
    <form class="stack" method="post" action="/posts" on_response={:submitted}>
      <p class="error" role="alert">{message}</p>
      <p class={PostFormStyles.field}>
        <label>Title <input name="title" value={@title} required="required" ref={:title} on_input={:change_title} /></label>
        <output aria-live="polite" aria-label="Title character count">{count_label(@title)}</output>
      </p>
      <p class={PostFormStyles.field}>
        <label>Body <textarea name="body" required="required" ref={:body} on_input={:change_body}>{"\n" + @body}</textarea></label>
        <output aria-live="polite" aria-label="Body character count">{count_label(@body)}</output>
      </p>
      <button type="submit">Create draft</button>
    </form>
  end
end
