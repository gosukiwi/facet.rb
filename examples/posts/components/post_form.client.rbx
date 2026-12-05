require_relative "counted_field.client.rbx"

class PostForm
  def initialize(_value = nil)
    @submission_error = nil
  end

  def submitted(response)
    if response.status == 201
      response.navigate("/posts/#{response.body.fetch('id')}")
    elsif response.status == 422
      @submission_error = response.body.fetch("error").to_s
    else
      @submission_error = "Could not submit the post."
    end
  end

  def render(error:, title:, body:)
    title = title.gsub("\r", "").gsub("\n", "")
    body = body.gsub("\r\n", "\n").gsub("\r", "\n")
    message = @submission_error || error
    <form class="stack" method="post" action="/posts" on_response={:submitted}>
      <p class="error" role="alert">{message}</p>
      <CountedField name="title" caption="Title" value={title} />
      <CountedField name="body" caption="Body" value={body} multiline={true} />
      <button type="submit">Create draft</button>
    </form>
  end
end
