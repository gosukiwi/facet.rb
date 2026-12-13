# Isolated route server fixture

From this directory, materialize the route test and run it with the pinned toolchain:

```sh
cp test/routes/isolated_test.rb.fixture test/routes/isolated_test.rb
env -u OAUTH_CLIENT_ID bundle exec ../../../bin/facet test test/routes/isolated_test.rb
rm test/routes/isolated_test.rb
```

The Ruby integration test materializes the file in a temporary app and checks the build count.
