require_relative "../sibling_keys.client.rbx"

module Page
  def self.render(_request)
    <main>
      <script>
        window.facetWarnings = [];
        window.facetLogs = [];
        window.facetErrors = [];
        const originalWarn = console.warn.bind(console);
        console.warn = (...args) => {
          window.facetWarnings.push(args.map(String).join(" "));
          originalWarn(...args);
        };
        const originalLog = console.log.bind(console);
        console.log = (...args) => {
          window.facetLogs.push(args.map(String).join(" "));
          originalLog(...args);
        };
        const originalError = console.error.bind(console);
        console.error = (...args) => {
          window.facetErrors.push(args.map(String).join(" "));
          originalError(...args);
        };
      </script>
      <script type="module" src="/assets/facet.js"></script>
      <SiblingKeysDemo />
    </main>
  end
end
