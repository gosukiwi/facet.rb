import_css "./post_form.module.css", as: PostFormStyles

class PostForm
  def initialize(value = {})
    @title = value.fetch("title", "").gsub("\r", "").gsub("\n", "")
    @body = value.fetch("body", "").gsub("\r\n", "\n").gsub("\r", "\n")
    @submission_error = nil
    @errors = nil
    @pending = false
    @show_preview = false
    @copied = false
  end

  def change_title(event)
    @title = event.value
  end

  def change_body(event)
    @body = event.value
    @copied = false
  end

  def count_label(text)
    count = text.length
    "#{count} #{count == 1 ? 'character' : 'characters'}"
  end

  def saving
    @pending = true
  end

  def submitted(response)
    @pending = false
    if response.status == 200
      response.navigate(response.body.fetch("location"))
    elsif response.status == 422
      @submission_error = nil
      @errors = response.body.fetch("errors")
      if @errors.key?("title")
        ref(:title).focus
      elsif @errors.key?("body")
        ref(:body).focus
      end
    else
      @errors = {}
      @submission_error = "Could not submit the post."
    end
  end

  def toggle_preview
    @show_preview = !@show_preview
    @copied = false
  end

  def preview_copied(event)
    @copied = event.detail.fetch("copied") == true
  end

  def markdown_preview
    return unless @show_preview

    <div class="draft_preview" role="region" aria-label="Markdown preview" js_adapter="markdown_preview" options={{"source" => @body}} on_copied={:preview_copied}></div>
  end

  def render(form_id:, action:, errors: {})
    preview_label = @show_preview ? "Hide Markdown preview" : "Show Markdown preview"
    title_error_id = "#{form_id}-title-errors"
    body_error_id = "#{form_id}-body-errors"
    field_errors = @errors || errors
    title_errors = field_errors.fetch("title", [])
    body_errors = field_errors.fetch("body", [])
    <form class="stack" method="post" action={action} on_request_start={:saving} on_response={:submitted}>
      <p class="error" role="alert">{@submission_error}</p>
      <p class={PostFormStyles.field}>
        <label>Title <input name="title" value={@title} required="required" aria-invalid={!title_errors.empty?} aria-describedby={title_error_id} ref={:title} on_input={:change_title} /></label>
        <span id={title_error_id} class="error">{title_errors.join(" ")}</span>
        <output aria-live="polite" aria-label="Title character count">{count_label(@title)}</output>
      </p>
      <p class={PostFormStyles.field}>
        <label>Body <textarea name="body" required="required" aria-invalid={!body_errors.empty?} aria-describedby={body_error_id} ref={:body} on_input={:change_body}>{"\n" + @body}</textarea></label>
        <span id={body_error_id} class="error">{body_errors.join(" ")}</span>
        <output aria-live="polite" aria-label="Body character count">{count_label(@body)}</output>
      </p>
      <button class="button_secondary" type="button" aria-expanded={@show_preview} on_click={:toggle_preview}>{preview_label}</button>
      <.MarkdownPreview />
      <output aria-live="polite">{@copied ? "Copied" : ""}</output>
      <button type="submit" disabled={@pending}>{@pending ? "Saving…" : "Create draft"}</button>
    </form>
  end
end
