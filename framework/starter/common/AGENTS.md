# Working on this Facet app

Read [README.md](README.md) for the toolchain and [DATABASE.md](DATABASE.md)
for database setup. Run `facet start` after cloning, then use `facet dev`
from the app root.

## Writing Facet code

Facet compiles Ruby ahead of time with Spinel. Check the guide for this
runtime before using a framework API. The [guide index](.facet/runtime/guide/README.md)
is available offline after setup.

| Task | Read |
| --- | --- |
| Pages, layouts, form handlers, middleware | [Routing](.facet/runtime/guide/routing.md) |
| Server RBX, CSS Modules, client components, events, JS interop | [Views and browser components](.facet/runtime/guide/views-and-browser.md) |
| Database connections and migrations | [Data and migrations](.facet/runtime/guide/data-and-migrations.md) |
| Sessions, cookies, flash, rate limits | [Sessions and security](.facet/runtime/guide/sessions-and-security.md) |
| App tests and production builds | [Testing and deployment](.facet/runtime/guide/testing-and-deploy.md) |
| Caching, jobs, mail, reporting | [Feature guides](.facet/runtime/guide/README.md#feature-guides) |
| Commands and environment variables | [CLI reference](.facet/runtime/guide/cli-and-env.md) |

## App conventions

- Start with the notes demo in `app/notes/` when adding a route. Put GET views
  in `page.rbx` and form handlers in `route.rb`. Use `Facet.path` for app URLs
  and `Facet.asset_path` for asset URLs.
- Pass data into RBX views and components as render arguments or locals. Keep
  validation and app behavior in `operations/` and SQL in `repositories/`.
- For browser interaction, import a `.client.rbx` component from a server view.
  The server renders the initial HTML. Keep state in Ruby instance variables
  on the component and return a single root element from `render`. See the
  README for the additional WebAssembly build step.
- Put shared styles in `assets/global.css` and database changes in numbered
  SQL files under `migrations/`. Follow `DATABASE.md` to apply migrations
  with the app's selected database.
- Edit source files and run `facet build` to regenerate `build/`. Keep local
  database files, credentials, and the `.facet/` runtime link out of Git.
- The pre-push hook runs `facet format --check` and `facet lint` automatically.
  Use `facet format` to fix layout offenses.
