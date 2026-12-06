require_relative "../parent.client.rbx"

module Page
  def self.render(_request)
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <NestedEditorParent />
    </main>
  end
end
