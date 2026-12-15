require_relative "../parent.client.rbx"
require_relative "../panel.client.rbx"

module Page
  def self.render(request)
    caption = "Server <em>details</em> & notes"
    return nested(caption + " — é 🍏") if request.query_params["nested"] == "1"

    caption += "é" * 32_769 if request.query_params["large"] == "1"
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <NestedEditorParent><p id="server-children"><strong>{caption}</strong></p></NestedEditorParent>
    </main>
  end

  def self.nested(caption)
    twin = panel(caption)
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <NestedEditorPanel name="tree">
        <NestedEditorPanel name="visible"><div id="left">{twin}</div><div id="right">{twin}</div></NestedEditorPanel>
        <NestedEditorPanel name="hidden" initially_hidden={true}>{twin}</NestedEditorPanel>
      </NestedEditorPanel>
      <NestedEditorPanel name="other">
        <NestedEditorPanel name="other child"><p>Other tree</p></NestedEditorPanel>
      </NestedEditorPanel>
    </main>
  end

  def self.panel(caption)
    <NestedEditorPanel name="twin"><p>{caption}</p></NestedEditorPanel>
  end
end
