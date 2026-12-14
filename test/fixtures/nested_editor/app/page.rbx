require_relative "../parent.client.rbx"

module Page
  def self.render(_request)
    caption = "Server <em>details</em> & notes"
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <NestedEditorParent><p id="server-children"><strong>{caption}</strong></p></NestedEditorParent>
    </main>
  end
end
