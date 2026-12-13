# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "net/http"
require "uri"
require "sqlite3"

module OAuthFixture
  def assert_compiled_oauth_callback(port)
    http = Net::HTTP.new("127.0.0.1", port)
    [nil, "provider-code"].each do |code|
      start = http.get("/auth/google")
      assert_equal 303, start.code.to_i
      assert_equal "no-store", start.fetch("cache-control")

      query = URI(start.fetch("location")).query
      assert_includes query.split("&"), "provider_context=%FF"
      authorization = URI.decode_www_form(query).to_h
      cookie = start.fetch("set-cookie").split(";").first
      fields = {"state" => authorization.fetch("state")}
      fields["code"] = code if code
      callback = http.get("/tenant/auth/google/callback?#{URI.encode_www_form(fields)}", {"Cookie" => cookie})

      if code
        assert_equal 200, callback.code.to_i
        path_code, provider_code, verifier = JSON.parse(callback.body)
        assert_equal ["tenant", code], [path_code, provider_code]
        challenge = [Digest::SHA256.digest(verifier)].pack("m0").tr("+/", "-_").delete_suffix("=")
        assert_equal authorization.fetch("code_challenge"), challenge
      else
        assert_equal [400, "invalid_callback"], [callback.code.to_i, callback.body]
      end
    end
  end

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
