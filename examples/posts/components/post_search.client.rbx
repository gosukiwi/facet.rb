import_css "./post_search.module.css", as: PostSearchStyles

class PostSearch
  def initialize(value)
    @query = value.fetch("query")
    @search_url = value.fetch("search_url")
    @suggestions = []
    @message = ""
    @highlight = -1
    @open = false
    @composing = false
  end

  def changed(event)
    @query = event.value
    @suggestions = []
    @highlight = -1
    @open = false
    @message = ""
    if @query.strip.empty?
      request.cancel(method: :get)
    else
      request.get(@search_url, query: {"q" => @query}, as: :json, on_response: :received)
    end
  end

  def received(response)
    @highlight = -1
    if response.status == 200
      @suggestions = response.body
      @open = !@suggestions.empty?
    else
      @suggestions = []
      @open = false
      @message = "Suggestions unavailable. Submit the form to search."
    end
  end

  def composition_started
    @composing = true
  end

  def composition_ended
    @composing = false
  end

  def keydown(event)
    return if @composing

    case event.key
    when "ArrowDown", "ArrowUp"
      return if @suggestions.empty?
      @open = true
      if event.key == "ArrowDown"
        @highlight = (@highlight + 1) % @suggestions.length
      else
        @highlight = @highlight <= 0 ? @suggestions.length - 1 : @highlight - 1
      end
      event.prevent_default
    when "Enter"
      if @open && @highlight >= 0 && @highlight < @suggestions.length
        @query = @suggestions[@highlight].fetch("title")
        @suggestions = []
        @highlight = -1
        @open = false
        request.cancel(method: :get)
        event.prevent_default
      end
    when "Escape"
      if @open
        @open = false
        @highlight = -1
        request.cancel(method: :get)
        event.prevent_default
      end
    end
  end

  def suggestion(post, index, list_id)
    <li role="presentation"><a id={"#{list_id}-option-#{post.fetch('id')}"} role="option" aria-selected={index == @highlight} href={post.fetch("path")} tabindex="-1">{post.fetch("title")}</a></li>
  end

  def render(id:, action:, search_url:)
    list_id = "#{id}-suggestions"
    active_id = @open && @highlight >= 0 ? "#{list_id}-option-#{@suggestions[@highlight].fetch('id')}" : nil
    links = @open ? @suggestions.each_with_index.map { |post, index| suggestion(post, index, list_id) } : []
    <form class={PostSearchStyles.field} method="get" action={action} role="search">
      <label>Search titles <input type="search" name="q" value={@query} role="combobox" aria-autocomplete="list" aria-expanded={@open} aria-controls={list_id} aria-activedescendant={active_id} on_input={:changed} on_keydown={:keydown} on_compositionstart={:composition_started} on_compositionend={:composition_ended} /></label>
      <button type="submit">Search</button>
      <p role="status">{@message}</p>
      <ul id={list_id} aria-label="Suggestions" role="listbox">{links}</ul>
    </form>
  end
end
