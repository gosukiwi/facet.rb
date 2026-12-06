const [id, markup, stylesheet, done] = arguments;

async function append() {
  if (stylesheet) {
    const previous = document.getElementById("facet-test-modules");
    await new Promise((resolve, reject) => {
      const link = document.createElement("link");
      link.rel = "stylesheet";
      link.href = stylesheet;
      link.onload = () => {
        previous?.remove();
        link.id = "facet-test-modules";
        resolve();
      };
      link.onerror = () => {
        link.remove();
        reject(new Error("Could not load " + stylesheet));
      };
      document.head.append(link);
    });
  }

  const { componentsReady } = await import("/assets/facet.js");
  const component = document.createElement("div");
  component.id = id;
  component.innerHTML = markup;
  document.body.append(component);

  await componentsReady(component);
  done(null);
}

append().catch(error => done(String(error)));
