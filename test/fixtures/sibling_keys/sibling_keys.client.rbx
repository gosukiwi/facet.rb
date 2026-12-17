require_relative "keyed_counter.client.rbx"

class SiblingKeysDemo
  def initialize
    @ready = false
    @order = ["alpha", "beta", "gamma"]
    @values = {"alpha" => "alpha", "beta" => "beta", "gamma" => "gamma"}
    @counters = ["first", "second"]
    @single_key_version = 0
    @multi_items = [["a", "A"], ["b", "B"]]
  end

  def mounted
    @ready = true
  end

  def edit_alpha(event)
    @values["alpha"] = event.value
  end

  def edit_beta(event)
    @values["beta"] = event.value
  end

  def edit_gamma(event)
    @values["gamma"] = event.value
  end

  def reorder_html
    @order = @order.reverse
  end

  def reorder_counters
    @counters = @counters.reverse
  end

  def change_single_key
    @single_key_version += 1
  end

  def reorder_multi
    @multi_items = @multi_items.reverse
  end

  def change_multi_key
    @multi_items = @multi_items.map { |key, label| key == "a" ? ["a2", label] : [key, label] }
  end

  def html_row(key)
    case key
    when "alpha"
      <li key="alpha" data-row="alpha">
        <input id="input-alpha" value={@values["alpha"]} on_input={:edit_alpha} />
        <output id="output-alpha">{@values["alpha"]}</output>
      </li>
    when "beta"
      <li key="beta" data-row="beta">
        <input id="input-beta" value={@values["beta"]} on_input={:edit_beta} />
        <output id="output-beta">{@values["beta"]}</output>
      </li>
    else
      <li key="gamma" data-row="gamma">
        <input id="input-gamma" value={@values["gamma"]} on_input={:edit_gamma} />
        <output id="output-gamma">{@values["gamma"]}</output>
      </li>
    end
  end

  def counter(key)
    <KeyedCounter key={key} value={key} />
  end

  def multi_root(label:)
    [multi_part(label, 1), multi_part(label, 2)]
  end

  def multi_part(label, part)
    <p class="multi" data-group={label} data-part={part}>{label}-{part}</p>
  end

  def multi_entry(key, label)
    <.MultiRoot key={key} label={label} />
  end

  def render
    single_key = "single-#{@single_key_version}"
    <section id="sibling-keys" data-ready={@ready}>
      <button id="reorder-html" type="button" on_click={:reorder_html}>Reorder HTML</button>
      <ul id="html-rows">{@order.map { |key| html_row(key) }}</ul>

      <button id="reorder-counters" type="button" on_click={:reorder_counters}>Reorder counters</button>
      <button id="change-key" type="button" on_click={:change_single_key}>Change key</button>
      <div id="counters">
        {@counters.map { |key| counter(key) }}
        <KeyedCounter key={single_key} value="single" />
      </div>

      <button id="reorder-multi" type="button" on_click={:reorder_multi}>Reorder multi-root</button>
      <button id="change-multi-key" type="button" on_click={:change_multi_key}>Change multi-root key</button>
      <div id="multi-list">{@multi_items.map { |key, label| multi_entry(key, label) }}</div>

      <div id="duplicate-keys"><span key="duplicate">A</span><span key="duplicate">B</span></div>
    </section>
  end
end
