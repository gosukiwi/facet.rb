class CountedField
  def initialize(text = "")
    @text = text
  end

  def update(text)
    @text = text
  end

  def label
    count = @text.length
    "#{count} #{count == 1 ? 'character' : 'characters'}"
  end

  def render(name:, caption: "", multiline: false)
    caption = name if caption.empty?
    field = multiline ? render_textarea(name) : render_input(name)
    <p>
      <label>{caption} {field}</label>
      <output aria-live="polite" aria-label={"#{caption} character count"}>{label}</output>
    </p>
  end

  def render_input(name)
    <input name={name} value={@text} required="required" />
  end

  def render_textarea(name)
    <textarea name={name} required="required">{"\n" + @text}</textarea>
  end
end
