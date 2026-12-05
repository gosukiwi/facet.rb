require_relative "counted_field.client.rbx"
import_css "./counted_field.module.css", as: BodyFieldStyles

class PostForm
  def initialize(_value = nil)
    @submission_error = nil
    @show_preview = false
    @copied = false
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

  def change_body(event)
    @body = event.value
    @copied = false
  end

  def toggle_preview
    @show_preview = !@show_preview
    @copied = false
  end

  def preview_copied(event)
    @copied = event.detail.fetch("copied") == true
  end

  def markdown_preview
    <div class="draft_preview" role="region" aria-label="Markdown preview" js_adapter="markdown_preview" options={{"source" => @body}} on_copied={:preview_copied}></div>
  end

  def render(error:, title:, body:)
    title = title.gsub("\r", "").gsub("\n", "")
    @body = body.gsub("\r\n", "\n").gsub("\r", "\n") if @body.nil?
    body_count = @body.length
    preview_label = @show_preview ? "Hide Markdown preview" : "Show Markdown preview"
    message = @submission_error || error
    <form class="stack" method="post" action="/posts" on_response={:submitted}>
      <p class="error" role="alert">{message}</p>
      <CountedField name="title" caption="Title" value={title} />
      <p class={BodyFieldStyles.field}>
        <label>Body <textarea name="body" required="required" on_input={:change_body}>{"\n" + @body}</textarea></label>
        <output aria-live="polite" aria-label="Body character count">{body_count} {body_count == 1 ? "character" : "characters"}</output>
      </p>
      <button class="button_secondary" type="button" aria-expanded={@show_preview} on_click={:toggle_preview}>{preview_label}</button>
      {markdown_preview if @show_preview}
      <output aria-live="polite">{@copied ? "Copied" : ""}</output>
      <button type="submit">Create draft</button>
    </form>
  end
end
