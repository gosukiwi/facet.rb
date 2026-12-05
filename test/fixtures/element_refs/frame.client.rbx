require_relative "form.client.rbx"

class Frame
  def initialize
    @show = true
  end

  def toggle
    @show = !@show
  end

  def focus_title
    ref(:title).focus
  end

  def render
    <section>
      <h2>Frame</h2>
      <button on_click={:focus_title}>Focus frame title</button>
      <input ref={:title} placeholder="Frame title" />
      <input ref={:duplicate} placeholder="Frame duplicate" />
      <button on_click={:toggle}>Toggle nested form</button>
      {nested_form}
    </section>
  end

  def nested_form
    if @show
      <RefForm />
    end
  end
end
