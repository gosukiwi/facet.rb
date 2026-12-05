require_relative "../frame.client.rbx"
require_relative "../form.client.rbx"

module Page
  def self.render(_operations, _params)
    <main>
      <script type="module" src="/assets/facet.js"></script>
      <h1>Element refs</h1>
      <Frame />
      <RefForm />
      <RefForm />
    </main>
  end
end
