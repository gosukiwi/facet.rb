# Facet CLI distribution notices

Third-party notices are included in this directory and alongside the files
under `framework/browser/vendor/`.

- [Homebrew Portable Ruby 4.0.7](https://formulae.brew.sh/formula/portable-ruby)
  uses [Ruby 4.0.7 source](https://cache.ruby-lang.org/pub/ruby/4.0/ruby-4.0.7.tar.gz).
  The [Linux bottle recipe](https://github.com/Homebrew/homebrew-core/blob/669d8a99b57d91240660726545a56e677c578069/Formula/p/portable-ruby.rb)
  also uses [libffi 3.8.0](https://github.com/libffi/libffi/releases/tag/v3.8.0),
  [libxcrypt 4.5.2](https://github.com/besser82/libxcrypt/releases/tag/v4.5.2), and
  [zlib 1.3.2](https://github.com/madler/zlib/releases/tag/v1.3.2).
- [WASI SDK 34](https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34)
  includes [LLVM](https://github.com/llvm/llvm-project/tree/895aa2c896ad)
  and [wasi-libc](https://github.com/WebAssembly/wasi-libc/tree/2e6fb9d8ee0c).
- [Nokolexbor 0.8.0](https://rubygems.org/gems/nokolexbor/versions/0.8.0-arm64-darwin)
  is distributed under the MIT license and includes Lexbor.
- [pg 1.7.0](https://rubygems.org/gems/pg/versions/1.7.0-arm64-darwin)
  includes PostgreSQL's libpq and OpenSSL in its binary gem.
- RuboCop and its Ruby gem dependencies use the versions pinned in
  `Gemfile.lock`. Their license and notice files are included under their
  respective gem names.
- [SQLite 3.54.1](https://sqlite.org/releaselog/3_54_1.html) is in the
  public domain. The Linux x86_64 CLI includes its static archive.
- [browser_wasi_shim](https://www.npmjs.com/package/@bjorn3/browser_wasi_shim)
  and [morphdom](https://www.npmjs.com/package/morphdom) use the versions
  pinned in Facet's npm lockfile.
- [Lightning CSS 1.33.0](https://github.com/parcel-bundler/lightningcss/tree/v1.33.0)
  supplies the native CSS Modules compiler under the Mozilla Public License 2.0.
  The archive includes its license as `lightningcss-LICENSE`.
