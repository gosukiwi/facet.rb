require "facet"
require "query_caption"

module SearchField
  def self.render(query)
    <section>
      <label for="query">{QUERY_CAPTION}</label>
      <input id="query" value={query} />
      <label>Notes <textarea>{query}</textarea></label>
      <output aria-label="Current query">{query}</output>
    </section>
  end
end
