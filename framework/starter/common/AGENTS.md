# Working on this Facet app

Read [README.md](README.md) for the toolchain and [DATABASE.md](DATABASE.md)
for database setup. Run `facet start` after cloning, then use `facet dev`
from the app root.

- Start with the notes demo in `app/notes/` when adding a route. Put GET views
  in `page.rbx` and form handlers in `route.rb`. Use `Facet.path` for app URLs
  and `Facet.asset_path` for asset URLs.
- Pass data into RBX views and components as render arguments or locals. Keep
  validation and app behavior in `operations/` and SQL in `repositories/`.
- Put shared styles in `assets/global.css` and database changes in numbered
  SQL files under `migrations/`. Follow `DATABASE.md` to apply migrations
  with the app's selected database.
- Edit source files and run `facet build` to regenerate `build/`. Keep local
  database files, credentials, and the `.facet/` runtime link out of Git.
- The pre-push hook runs `facet format --check` and `facet lint` automatically.
  Use `facet format` to fix layout offenses.
