# frozen_string_literal: true

require "fileutils"
require "sqlite3"

module OAuthFixture
  def write_oauth_app(app)
    framework = File.expand_path("../../framework", __dir__)
    database = File.join(app, "sessions.sqlite3")
    SQLite3::Database.new(database) do |db|
      db.execute_batch(File.read(File.join(framework, "facet/session/schema/sqlite.up.sql")))
    end

    File.write(File.join(app, "spin.toml"), <<~TOML)
      [package]
      name = "facet-oauth"
      [dependencies]
      facet = { path = #{framework.dump} }
    TOML
    File.write(File.join(app, "application.rb"), <<~RUBY_SOURCE)
      require "facet/sqlite"

      Application = Facet::Application.new(
        operations: ->(_services) { nil },
        database: ->(_build, _args) { Facet::SQLite.open(#{database.dump}) },
        session: 3600
      )
    RUBY_SOURCE

    FileUtils.mkdir_p(File.join(app, "app/auth/google"))
    File.write(File.join(app, "app/auth/google/route.rb"), <<~RUBY_SOURCE)
      require "facet/oauth"

      module GoogleStartRoute
        OAUTH = Facet::OAuth.new(
          provider: :google, authorization_url: "https://provider.test/authorize?provider_context=%FF",
          client_id: "test", redirect_uri: "https://app.test/tenant/auth/google/callback", scopes: ["profile"]
        )

        def self.get(request)
          OAUTH.redirect(request)
        end
      end
    RUBY_SOURCE
    FileUtils.mkdir_p(File.join(app, "app/[code]/auth/google/callback"))
    File.write(File.join(app, "app/[code]/auth/google/callback/route.rb"), <<~RUBY_SOURCE)
      require_relative "../../../../auth/google/route"

      module GoogleCallbackRoute
        def self.get(request)
          result = GoogleStartRoute::OAUTH.callback(request)
          return Response.text(result.error.to_s, 400) if result.error

          Response.json([request.params["code"], result.code, result.code_verifier])
        end
      end
    RUBY_SOURCE
  end
end
