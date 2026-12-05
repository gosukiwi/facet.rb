import_css "./counted_field.module.css", as: CountedFieldStyles

class CountedField
  def initialize(text = "")
    @text = text
  end

  def change_text(event)
    @text = event.value
  end

  def label
    count = @text.length
    "#{count} #{count == 1 ? 'character' : 'characters'}"
  end

  def render(name:, caption: "", multiline: false)
    caption = name if caption.empty?
    field = multiline ? render_textarea(name) : render_input(name)
    <p class={CountedFieldStyles.field}>
      <label>{caption} {field}</label>
      <output aria-live="polite" aria-label={"#{caption} character count"}>{label}</output>
    </p>
  end

  def render_input(name)
    <input name={name} value={@text} required="required" on_input={:change_text} />
  end

  def render_textarea(name)
    <textarea name={name} required="required" on_input={:change_text}>{"\n" + @text}</textarea>
  end
end
