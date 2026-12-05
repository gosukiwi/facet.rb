class RefForm
  def initialize
    @invalid = false
    @count = 0
    @show_later = false
    @duplicate = true
  end

  def submitted(response)
    @invalid = response.status == 422
    ref(:error).focus if @invalid
  end

  def rerender
    @count += 1
    @show_later = true
    @duplicate = false
  end

  def focus_root
    ref(:root).focus
  end

  def focus_later
    ref(:later).focus
  end

  def focus_duplicate
    ref(:duplicate).focus
  end

  def render
    <form ref={:root} tabindex="-1" method="post" action="/validate" on_response={:submitted}>
      <h2>Form</h2>
      <input name="title" ref={:title} placeholder="Title" />
      <button type="submit">Submit</button>
      <button type="button" on_click={:rerender}>Rerender</button>
      <button type="button" on_click={:focus_root}>Focus form root</button>
      <button type="button" on_click={:focus_later}>Focus missing</button>
      <button type="button" on_click={:focus_duplicate}>Focus duplicate</button>
      <input ref={:duplicate} placeholder="Duplicate" />
      {extra_duplicate}
      {later}
      <output>{@count}</output>
      {error}
    </form>
  end

  def extra_duplicate
    if @duplicate
      <input ref={:duplicate} placeholder="Duplicate" />
    end
  end

  def later
    if @show_later
      <input ref={:later} placeholder="Later" />
    end
  end

  def error
    if @invalid
      <input ref={:error} value="Title is required" />
    end
  end
end
