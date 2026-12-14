require_relative "../parent.client.rbx"

module Page
  def self.render(request)
    caption = "Server <em>details</em> & notes"
    caption += "é" * 32_769 if request.query_params["large"] == "1"
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <NestedEditorParent><p id="server-children"><strong>{caption}</strong></p></NestedEditorParent>
    </main>
  end
end
