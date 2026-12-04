require_relative "counted_field.client.rbx"

module PostForm
  def self.render(error:, title:, body:)
    title = title.gsub("\r", "").gsub("\n", "")
    body = body.gsub("\r\n", "\n").gsub("\r", "\n")
    <form method="post" action="/posts">
      <p role="alert">{error}</p>
      <CountedField name="title" caption="Title" value={title} />
      <CountedField name="body" caption="Body" value={body} multiline={true} />
      <button type="submit">Create post</button>
    </form>
  end
end
