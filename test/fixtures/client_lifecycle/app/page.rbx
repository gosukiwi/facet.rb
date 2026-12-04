require_relative "../lifecycle_parent.client.rbx"

module Page
  def self.render(_operations, _params)
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <LifecycleParent />
    </main>
  end
end
