require "minitest/autorun"
require "fileutils"
require "open3"
require "shellwords"
require "tmpdir"

class AppTest < Minitest::Test
  CLI = File.expand_path("../bin/facet", __dir__)
  RUNTIME = File.expand_path("../framework", __dir__)

  def test_selected_operation_compiles_without_an_application_and_reports_assertions
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_app do |app|
      write(app, "operations/total.rb", "def total(count, price) = count * price\n")
      write(app, "test/operations/nested/total_test.rb", <<~RUBY)
        require_relative "../../../operations/total"

        test "totals the order" do
          assert_equal "spinel", RUBY_ENGINE
          assert_equal 12, total(3, 4)
        end
      RUBY
      write(app, "test/operations/other_test.rb", 'test("unselected") { assert_equal 1, 2 }')
      write(app, "test/routes/broken_test.rb", 'raise "This suite requires a server"')
      path = "test/operations/nested/total_test.rb"

      output, status = facet_test(app, path)
      assert status.success?, output
      assert_includes output, "totals the order"
      refute_includes output, "unselected"
      refute_path_exists File.join(app, "build")
      assert_empty Dir.glob(File.join(app, "**/*.expected"))

      source = File.join(app, path)
      File.write(source, File.read(source).sub("assert_equal 12", "assert_equal 13"))
      output, status = facet_test(app, path)
      refute status.success?, output
      assert_includes output, "totals the order"
      assert_includes output, "assert_equal"
      assert_includes output, "13"
      assert_includes output, "12"
    end
  end

  def test_operation_suite_compiles_once_and_runs_each_file_in_isolation
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_app do |app|
      write(app, "test/support/order.rb", <<~RUBY)
        ENV["OPERATION_IMPORTS"] = (ENV.fetch("OPERATION_IMPORTS", "0").to_i + 1).to_s
        def order_total = 12
      RUBY
      write(app, "test/support/qualified_helpers.rb", "module QualifiedHelpers; end\n")
      write(app, "test/support/nested_helpers.rb", "module TestHelpers; module Nested; end; end\n")
      write(app, "test/support/inherited.rb", <<~RUBY)
        class InheritedIntermediate < InheritedBase
        end
        class InheritedDerived < InheritedIntermediate
        end
        class SharedInheritedDerived < InheritedIntermediate
          def label = InheritedFixture.new.label
        end
      RUBY
      %w[Broken Working].each do |name|
        write(app, "test/support/#{name.downcase}_inherited.rb", <<~RUBY)
          class #{name}InheritedReferenceBase < InheritedBase
          end
        RUBY
        write(app, "test/support/#{name.downcase}_inherited_reference.rb", <<~RUBY)
          class #{name}InheritedSupportDerived < #{name}InheritedReferenceBase
            def label = InheritedFixture.new.label
          end
        RUBY
      end
      write(app, "operations/external_helpers.rb", <<~RUBY)
        module ExternalHelpers
          def self.label = "application"
        end
      RUBY
      write(app, "test/support/broken_case.rb", <<~RUBY)
        require_relative "order.rb"
        require_relative "fixtures/broken_fixture"
      RUBY
      write(app, "test/support/working_case.rb", <<~RUBY)
        require_relative "order.rb"
        require_relative "fixtures/working_fixture"
      RUBY
      write(app, "test/support/fixtures/broken_fixture.rb", <<~RUBY)
        class BrokenFixtureBase
          def total = 30
        end
        class ImportedFixture < BrokenFixtureBase
        end
      RUBY
      write(app, "test/support/fixtures/working_fixture.rb", <<~RUBY)
        class WorkingFixtureBase
          def total = 60
        end
        class ImportedFixture < WorkingFixtureBase
          def directory = File.basename(__dir__)
        end
      RUBY
      write(app, "test/operations/broken_test.rb", <<~RUBY)
        require_relative "../support/order"
        require_relative "../support/broken_case"
        require_relative "../support/qualified_helpers"
        require_relative "../support/nested_helpers"
        require_relative "../../operations/external_helpers"
        def helper = "broken"

        class BrokenBase
          def name = "broken"
        end
        class Helper < BrokenBase
        end
        class InheritedBase
          class InheritedFixture
            def label = "broken inherited"
          end
        end
        require_relative "../support/inherited"
        require_relative "../support/broken_inherited"
        require_relative "../support/broken_inherited_reference"
        class InheritedDerived
          def first_label = InheritedFixture.new.label
        end
        module QualifiedHelpers
          class Fixture < ::BrokenBase
          end
        end
        class ExternalHelpers::Fixture < BrokenBase
        end
        module ExternalHelpers
          class ReopenedFixture < ::BrokenBase
          end
          def self.first_reopened_fixture = ReopenedFixture.new
        end
        module TestHelpers
          class Broken
            def name = "broken nested"
          end
          class Nested::Fixture < Broken
          end
          def self.first_label = Nested::Fixture.new.name
        end

        test "first file uses its helper" do
          assert_equal "broken", helper
          assert_equal "broken", Helper.new.name
          assert_equal "broken inherited", InheritedDerived.new.first_label
          assert_equal "broken inherited", SharedInheritedDerived.new.label
          assert_equal "broken inherited", BrokenInheritedSupportDerived.new.label
          assert_equal "broken", QualifiedHelpers::Fixture.new.name
          assert_equal "broken", ExternalHelpers::Fixture.new.name
          assert_equal "broken", ExternalHelpers.first_reopened_fixture.name
          assert_equal "application", ExternalHelpers.label
          assert_equal "broken nested", TestHelpers::Nested::Fixture.new.name
          assert_equal "broken nested", TestHelpers.first_label
          assert_equal 30, ImportedFixture.new.total
          assert_equal 12, order_total
          assert_equal "1", ENV["OPERATION_IMPORTS"]
          ENV["OPERATION_LEAK"] = "dirty"
        end
        test("reports a failed assertion") { assert_equal 1, 2 }
      RUBY
      write(app, "test/operations/nested/working_test.rb", <<~RUBY)
        require_relative "../../support/order"
        require_relative "../../support/working_case"
        require_relative "../../support/qualified_helpers"
        require_relative "../../support/nested_helpers"
        require_relative "../../../operations/external_helpers"
        def helper(value) = value * 2

        class WorkingBase
          def name = "working"
        end
        class Helper < WorkingBase
        end
        class InheritedBase
          class InheritedFixture
            def label = "working inherited"
          end
        end
        require_relative "../../support/inherited"
        require_relative "../../support/working_inherited"
        require_relative "../../support/working_inherited_reference"
        class InheritedDerived
          def second_label = InheritedFixture.new.label
        end
        class QualifiedHelpers::Fixture < WorkingBase
        end
        class ::ExternalHelpers::Fixture < WorkingBase
        end
        module ExternalHelpers
          class ReopenedFixture < ::WorkingBase
          end
          def self.second_reopened_fixture = ReopenedFixture.new
        end
        module TestHelpers
          module Nested
            class Working
              def name = "working nested"
            end
            class Fixture < Working
            end
          end
        end
        module NestedHelpers
          class Helper
            def name = "nested"
          end
          def self.name = Helper.new.name
        end

        if ARGV.first == "--child"
          puts helper(5)
          exit 0
        end

        test "second file starts fresh and can re-exec" do
          assert_equal 8, helper(4)
          assert_equal "working", ::Helper.new.name
          assert_equal "working inherited", InheritedDerived.new.second_label
          assert_equal "working inherited", SharedInheritedDerived.new.label
          assert_equal "working inherited", WorkingInheritedSupportDerived.new.label
          assert_equal "working", QualifiedHelpers::Fixture.new.name
          assert_equal "working", ExternalHelpers::Fixture.new.name
          assert_equal "working", ExternalHelpers.second_reopened_fixture.name
          assert_equal "application", ::ExternalHelpers.label
          assert_equal "working nested", ::TestHelpers::Nested::Fixture.new.name
          assert_equal 60, ImportedFixture.new.total
          assert_equal "fixtures", ImportedFixture.new.directory
          assert_equal "nested", NestedHelpers.name
          assert_equal 12, order_total
          assert_equal "1", ENV["OPERATION_IMPORTS"]
          assert_equal nil, ENV["OPERATION_LEAK"]
          assert_equal "test", ENV["FACET_ENV"]
          assert_equal nil, ENV["FACET_DATABASE"]
          assert_equal "nested", File.basename(__dir__)
          assert_equal File.join(Dir.pwd, "test/operations/nested/working_test.rb"), __FILE__
          assert_equal [], ARGV
          assert_equal "10\\n", IO.popen([$PROGRAM_NAME, "--child"], &:read)
        end
      RUBY
      toolchain = File.join(app, "toolchain")
      compiler = File.realpath(File.join(ENV.fetch("SPINEL_DIR"), "spinel"))
      FileUtils.mkdir_p(toolchain)
      spin = File.join(ENV.fetch("SPINEL_DIR"), "spin")
      spin = File.join(ENV.fetch("SPINEL_DIR"), "bin", "spin") unless File.executable?(spin)
      File.symlink(File.realpath(spin), File.join(toolchain, "spin"))
      write(toolchain, "spinel", <<~SH)
        #!/bin/sh
        if [ "$1" != "--version" ]; then
          echo build >> "$OPERATION_BUILDS"
        fi
        exec #{Shellwords.escape(compiler)} "$@"
      SH
      File.chmod(0o755, File.join(toolchain, "spinel"))
      builds = File.join(app, "operation-builds")
      env = {"SPINEL_DIR" => toolchain, "OPERATION_BUILDS" => builds, "OPERATION_IMPORTS" => nil,
             "OPERATION_LEAK" => nil, "FACET_ENV" => "production", "FACET_DATABASE" => "existing.sqlite3"}

      output, status = facet_test(app, env: env)
      refute status.success?, output
      assert_includes output, "PASS first file uses its helper"
      assert_includes output, "FAIL reports a failed assertion: assert_equal expected 1, received 2"
      assert_includes output, "PASS second file starts fresh and can re-exec"
      assert_operator output.index("FAIL reports a failed assertion"), :<, output.index("PASS second file")
      assert_equal ["build"], File.readlines(builds, chomp: true)
      assert_includes output, "test/operations/broken_test.rb"
    end
  end

  def test_operation_suite_resolves_an_inherited_superclass
    assert_operation_helper_labels(<<~RUBY)
      class Base
        class Middle
          class Helper
            def label = LABEL
          end
        end
      end
      class Derived < Base
        class Inner < Middle
          def label = Helper.new.label
        end
      end
      test(LABEL) { assert_equal LABEL, Derived::Inner.new.label }
    RUBY
  end

  def test_operation_suite_resolves_a_helper_from_an_included_module
    assert_operation_helper_labels(<<~RUBY)
      class Helper
        def self.label = "top " + LABEL
      end
      module Definitions
        class Helper
          def self.label = "included " + LABEL
        end
      end
      class Derived
        BEFORE = Helper.label
        BEFORE_LAMBDA = (-> { Helper.label }).call
        def self.label = Helper.label
        label = -> { Helper.label }
        define_method(:deferred_label) { Helper.label }
        BEFORE_METHOD = new.deferred_label
        include Definitions
        AFTER = Helper.label
        FROM_LAMBDA = label.call
        def self.before = BEFORE
        def self.after = AFTER
      end
      test(LABEL) do
        assert_equal "top " + LABEL, Derived.before
        assert_equal "top " + LABEL, Derived::BEFORE_LAMBDA
        assert_equal "top " + LABEL, Derived::BEFORE_METHOD
        assert_equal "included " + LABEL, Derived.after
        assert_equal "included " + LABEL, Derived.label
        assert_equal "included " + LABEL, Derived::FROM_LAMBDA
        assert_equal "included " + LABEL, Derived.new.deferred_label
      end
    RUBY
  end

  def test_operation_suite_resolves_helpers_in_deferred_blocks
    assert_operation_helper_labels(<<~RUBY)
      module Definitions
        class Helper
          def self.label = LABEL
        end
      end
      class Derived
        label = -> { Helper.label }
        define_method(:label) { Helper.label }
        BEFORE_DEFINED = defined?(Helper)
        include Definitions
        AFTER = label.call
        def self.label
          if defined?(Helper) == "constant"
            Helper.label
          else
            defined?(Helper)
          end
        end
      end
      test(LABEL) do
        assert_equal LABEL, Derived::AFTER
        assert_equal nil, Derived::BEFORE_DEFINED
        assert_equal LABEL, Derived.label
        assert_equal LABEL, Derived.new.label
      end
    RUBY
  end

  def test_cached_shared_script_is_rejected_in_native_mail_render
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_mail_app do |app|
      write(app, "shared/cached_greeting.rbx", <<~RBX)
        module CachedGreeting
          BOOT =
            <script>boot()</script>
          WRAPPED =
            <div>{[BOOT]}</div>
          def self.render = WRAPPED
        end
      RBX
      write(app, "mailers/notices/welcome.rbx", <<~RBX)
        require_relative "../../shared/cached_greeting.rbx"
        module WelcomeMail
          def self.render
            <CachedGreeting />
          end
        end
      RBX
      write(app, "test/operations/cached_mail_test.rb", <<~RUBY)
        test "cached shared script is rejected and mail scope is restored" do
          error = nil
          begin
            WelcomeMail.render
          rescue RuntimeError => exception
            error = exception.message
          end
          assert_includes error, "literal script is not allowed in mail views"
          assert_includes CachedGreeting.render.markup, "<script>boot()</script>"
        end
      RUBY
      output, status = facet_test(app, "test/operations/cached_mail_test.rb")
      assert status.success?, output
      assert_includes output, "PASS cached shared script"
    end
  end

  def test_mail_view_renders_in_a_native_route
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_mail_app do |app|
      output, status = facet_test(app, "test/routes/welcome_test.rb")
      assert status.success?, output
      assert_includes output, "PASS native route renders email through an operation"
    end
  end

  def test_mail_view_renders_in_an_operation_test
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_mail_app do |app|
      output, status = facet_test(app, "test/operations/send_welcome_test.rb")
      assert status.success?, output
      assert_includes output, "PASS operation captures escaped mail HTML"
      refute_path_exists File.join(app, "build")
    end
  end

  def test_mail_view_checks_the_resolved_component_on_a_native_request
    skip "Set SPINEL_DIR and WASI_SDK to build the native app and client" unless ENV["SPINEL_DIR"] && ENV["WASI_SDK"]

    with_app do |app|
      write(app, "application.rb", <<~RUBY)
        Application = Facet::Application.new(operations: ->(_services) { "fixture" })
      RUBY
      write(app, "client/tally.client.rbx", <<~RBX)
        module EmailScope
        end

        class EmailScope::Counter
          def render
            <button>Client counter</button>
          end
        end
      RBX
      write(app, "app/home/page.rbx", <<~RBX)
        require_relative "../../client/tally.client.rbx"
        require_relative "../../shared/counter.rbx"

        module HomePage
          def self.render(_request)
            EmailScope::SharedCounter.render(interactive: true)
          end
        end
      RBX
      write(app, "shared/counter.rbx", <<~RBX)
        module EmailScope
          module SharedCounter
            def self.render(interactive:)
              if interactive
                return <Counter />
              end
              <p>Server fallback</p>
            end
          end
        end
      RBX
      write(app, "mailers/welcome.rbx", <<~RBX)
        require_relative "../shared/counter.rbx"

        module EmailScope
          module WelcomeMail
            def self.render(interactive:)
              return <div>
                <SharedCounter interactive={interactive} />
              </div>
            end
          end

          module DefaultMail
            def self.render(content: (
              <SharedCounter interactive={true} />
            ))
              content
            end
          end
        end

        module PreviewScope
          module Counter
            def self.render
              <p>Server counter</p>
            end
          end

          module WelcomeMail
            def self.render
              <Counter />
            end
          end
        end
      RBX
      write(app, "app/route.rb", <<~RUBY)
        module MailRoute
          def self.get(request)
            if request.params["shared"]
              Response.text(EmailScope::WelcomeMail.render(interactive: request.params["shared"] == "client").markup)
            elsif request.params["default"]
              Response.text(EmailScope::DefaultMail.render.markup)
            else
              Response.text(PreviewScope::WelcomeMail.render.markup)
            end
          rescue RuntimeError => error
            Response.text(error.message, 422)
          end
        end
      RUBY
      write(app, "test/routes/mail_test.rb", <<~RUBY)
        test "shares server views across web and mail and rejects browser output in mail" do
          browser = browser_session
          assert_includes browser.get("/home").body, 'data-ruby-component="tally"'

          fallback = browser.get("/?shared=server")
          assert_equal 200, fallback.status
          assert_includes fallback.body, "<p>Server fallback</p>"

          client = browser.get("/?shared=client")
          assert_includes client.body, "shared/counter.rbx:5: client component <Counter> is not allowed in mail views"
          assert_equal 422, client.status
          assert_includes browser.get("/home").body, 'data-ruby-component="tally"'

          default = browser.get("/?default=1")
          assert_equal 422, default.status
          assert_includes default.body, "shared/counter.rbx:5: client component <Counter> is not allowed in mail views"

          preview = browser.get("/")
          assert_equal 200, preview.status
          assert_equal "<p>Server counter</p>", preview.body
        end
      RUBY

      output, status = facet_test(app, "test/routes/mail_test.rb")
      assert status.success?, output
      assert_includes output, "PASS shares server views across web and mail and rejects browser output in mail"
    end
  end

  def test_mail_view_rejects_a_transitive_client_import
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_mail_app do |app|
      write(app, "shared/badge.client.rbx", <<~RBX)
        class MailBadge
          def render
            <p>Badge</p>
          end
        end
      RBX
      greeting = File.join(app, "mailers/notices/greeting.rbx")
      File.write(greeting, "require_relative \"../../shared/badge.client.rbx\"\n" + File.read(greeting))

      output, status = facet_test(app, "test/operations/send_welcome_test.rb")
      refute status.success?
      assert_match(%r{mailers/notices/greeting.rbx:1:.*badge.client.rbx.*not allowed in mail views}, output)
    end
  end

  def test_native_route_sessions
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]
    with_app do |app|
      write(app, "application.rb", <<~RUBY)
        module Fixture
          class Store
            attr_reader :writes
            def initialize; @records = {}; @writes = 0; end
            def load(key); @records[key]; end
            def replace(old_key, key, data, expires_at)
              @writes += 1
              @records.delete(old_key) if old_key
              @records[key] = {"data" => data, "expires_at" => expires_at}
            end
            def update_if_active(key, changes, now)
              @writes += 1
              record = @records[key]
              return unless record && record["expires_at"] > now
              changes.each { |name, change| change[0] ? record["data"][name] = change[1] : record["data"].delete(name) }
            end
            def delete(key); @writes += 1; @records.delete(key); end
          end
        end
        class Fixture::Operations
          def initialize(store); @store = store; end
          def writes; @store.writes; end
        end
        Application = Facet::Application.new(database: ->(_build, _args) { Fixture::Store.new },
          operations: ->(services) { Fixture::Operations.new(services.database) },
          session: ->(services) { Facet::SessionConfig.new(services.database, 300) })
      RUBY
      write(app, "app/route.rb", <<~RUBY)
        module Index
          def self.get(request)
            session = request.session
            user = if request.params["required"]
              session.fetch("user")
            elsif request.params["block"]
              session.fetch("user") { |key| key + " guest" }
            else
              session.fetch("user", "guest")
            end
            Response.text(user + ":" + request.cookie("theme") + ":" + request.operations.writes.to_s)
          rescue KeyError
            Response.text("Required session value missing", 400)
          end
          def self.post(request)
            request.session["user"] = request.form["user"]
            Response.redirect("/").with_cookie("theme=dark; Path=/")
          end
        end
      RUBY
      write(app, "test/routes/session_test.rb", <<~RUBY)
        test "session persists across requests" do
          author = browser_session
          assert_equal "guest::0", author.get("/").body
          assert_equal "user guest::0", author.get("/?block=yes").body
          assert_equal 400, author.get("/?required=yes").status
          assert_equal 303, author.post("/", form: {"user" => "Ada"}).status
          assert_equal "Ada:dark:1", author.get("/").body
          assert_equal "Ada:dark:1", author.get("/?block=yes").body
          assert_equal "Ada:dark:1", author.get("/?required=yes").body
          assert_equal "guest::1", browser_session.get("/").body
          assert_equal 303, author.post("/", form: {"user" => "Bea"}).status
          assert_equal "Bea:dark:2", author.get("/").body
        end
      RUBY
      output, status = facet_test(app, "test/routes/session_test.rb")
      assert status.success?, output
      assert_includes output, "PASS session persists across requests"
    end
  end

  def test_focused_route_run_reuses_build_for_isolated_servers
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_app do |app|
      fixture = File.join(__dir__, "fixtures/isolated_routes")
      %w[app application.rb migrations].each { |entry| FileUtils.cp_r(File.join(fixture, entry), app) }
      write(app, "test/routes/isolated_test.rb", File.read(File.join(fixture, "test/routes/isolated_test.rb.fixture")))
      write(app, "test/routes/unselected_test.rb", 'raise "unselected route test"')
      output, status = facet_test(app, "test/routes/isolated_test.rb", env: {"OAUTH_CLIENT_ID" => nil})
      assert status.success?, output
      assert_includes output, "PASS isolated servers reuse the build and clean up"
      assert_equal 1, output.scan(%r{/server\.rb -> .*?/server(?:\s|$)}).length, output
    end
  end

  def test_runs_both_suites_and_isolates_sessions_and_database
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]
    require "sqlite3"

    with_app do |app|
      write(app, "application.rb", <<~RUBY)
        require "sqlite3"

        Application = Facet::Application.new(database: ->(_build, _args) {
          db = SQLite3::Database.new(ENV.fetch("FACET_DATABASE"))
          db.execute("PRAGMA user_version = 77")
          db
        }, operations: ->(services) { services.database })
      RUBY
      write(app, "migrations/001_create_messages.up.sql", <<~SQL)
        CREATE TABLE messages (body TEXT);
        INSERT INTO messages (body) VALUES ('Fixture ' || (SELECT user_version FROM pragma_user_version));
      SQL
      write(app, "app/route.rb", <<~RUBY)
        module IndexRoute
          def self.get(request)
            return Response.text("Not found", 404) unless request.cookie("session") == "author"
            return Response.text("Bad request", 400) unless request.accepts_json?

            rows = request.operations.execute("SELECT body FROM messages")
            Response.json({"body" => rows[0][0]})
          end

          def self.post(request)
            return Response.text("Bad request", 400) unless request.accepts_json? && request.form["email"] == "author@example.org"

            expiry = case request.form["expiry"]
            when "past"
              "; Expires=Sat, 01 Jan 2000 00:00:00 GMT"
            when "future"
              "; Expires=Thu, 01 Jan 2026 00:00:10 GMT"
            when "max-age"
              "; Expires=Sat, 01 Jan 2000 00:00:00 GMT; Max-Age=5"
            when "delete"
              "; Expires=Thu, 01 Jan 2026 00:00:10 GMT; Max-Age=0"
            else
              ""
            end
            Response.redirect("/").with_cookie("session=author; Path=/; HttpOnly" + expiry)
          end
        end
      RUBY
      write(app, "test/operations/native_test.rb", <<~RUBY)
        test "native operation" do
          assert_equal "spinel", RUBY_ENGINE
        end
      RUBY
      write(app, "test/routes/cookies_test.rb", <<~RUBY)
        test "keeps cookies per session" do
          author = browser_session
          guest = browser_session
          assert_equal 303, author.post("/", form: {"email" => "author@example.org"}, accept: :json).status
          assert_equal 404, guest.get("/").status
          response = author.get("/", accept: :json)
          assert_equal 200, response.status
          assert_includes response.body, "Fixture"
          assert_equal "Fixture 77", response.json.fetch("body")
        end

        test "stops sending expired session cookies" do
          original_now = Time.method(:now)
          now = Time.utc(2026, 1, 1)
          Time.define_singleton_method(:now) { now }
          author = browser_session
          form = {"email" => "author@example.org"}
          sign_in = ->(expiry) { author.post("/", form: form.merge("expiry" => expiry), accept: :json) }
          status = -> { author.get("/", accept: :json).status }

          assert_equal 303, sign_in.call("future").status
          assert_equal 200, status.call
          now += 10
          assert_equal 404, status.call

          assert_equal 303, sign_in.call("max-age").status
          assert_equal 200, status.call
          now += 5
          assert_equal 404, status.call

          assert_equal 303, sign_in.call("session").status
          assert_equal 303, sign_in.call("past").status
          assert_equal 404, status.call

          now = Time.utc(2026, 1, 1)
          assert_equal 303, sign_in.call("session").status
          assert_equal 303, sign_in.call("delete").status
          assert_equal 404, status.call
        ensure
          Time.define_singleton_method(:now, original_now)
        end
      RUBY
      write(app, "configured.sqlite3", "existing database")
      write(app, "build/app.sqlite3", "existing app build database")
      temporary = File.join(app, "temporary workspace")
      FileUtils.mkdir_p(temporary)
      environment = {"FACET_ENV" => "production", "FACET_DATABASE" => File.join(app, "configured.sqlite3"),
                     "FACET_PORT" => "not a port", "FACET_BIND" => "", "TMPDIR" => temporary}

      output, status = facet_test(app, env: environment)
      assert status.success?, output
      assert_includes output, "native operation"
      assert_includes output, "keeps cookies per session"
      assert_includes output, "stops sending expired session cookies"
      assert_equal "existing database", File.read(File.join(app, "configured.sqlite3"))
      assert_equal ["app.sqlite3"], Dir.children(File.join(app, "build"))
      assert_equal "existing app build database", File.read(File.join(app, "build/app.sqlite3"))
      assert_empty Dir.children(temporary)
    end
  end

  def test_render_uses_the_html_from_a_server_component_without_starting_a_driver
    fixture = File.join(__dir__, "fixtures/component_render")
    with_app do |app|
      FileUtils.cp(File.join(fixture, "search_field.rbx"), app)
      FileUtils.cp(File.join(fixture, "query_caption.rb"), app)
      path = "test/components/forms/search_field_test.rb"
      write(app, path, File.read(File.join(fixture, "search_field_check.rb")))
      write(app, "test/components/forms/unselected_test.rb", 'raise "Unselected test file should not be loaded"')

      output, status = facet_test(app, path, env: {"FACET_WEBDRIVER" => "/missing-driver", "SPINEL_DIR" => "/missing-spinel"})
      assert status.success?, output
      assert_includes output, "PASS render exposes the server's escaped field value and output"
      refute_path_exists File.join(app, "build")
    end
  end

  def test_component_mount_page_links_built_stylesheets_and_includes_the_import_map
    require_relative "../framework/test_mount_page"

    Dir.mktmpdir do |build|
      FileUtils.mkdir_p(File.join(build, "assets"))
      %w[global.css modules.css].each { |name| File.write(File.join(build, "assets", name), "") }
      map = '<script type="importmap">{"imports":{"sample":"https://cdn.jsdelivr.net/npm/sample@1.2.3/main.mjs"}}</script>'
      page = Facet::TestMountPage.new(build, nil, javascript_import_map: map)
      response = page.dispatch("GET", "/", {}, nil, "", "")
      fragment = Nokolexbor::DocumentFragment.parse(response.body)
      assert_equal %w[/assets/global.css /assets/modules.css], fragment.css('link[rel="stylesheet"]').map { |link| link["href"] }
      assert_equal [map, '<script type="module" src="/assets/facet.js"></script>'],
                   response.body.scan(%r{<script type="(?:importmap|module)"[^>]*>.*?</script>})
    rescue Errno::EACCES, Errno::EPERM => error
      skip error.message
    ensure
      page&.close
    end
  end

  def test_component_render_supports_facet_runtime_without_a_server_entry
    with_app do |app|
      write(app, "layout.rbx", <<~RBX)
        module RuntimeLayout
          def self.render
            <div><FacetRuntime /><p>Content</p></div>
          end
        end
      RBX
      path = "test/components/layout_test.rb"
      write(app, path, <<~RUBY)
        require_component "layout.rbx"
        test "standalone runtime tag" do
          assert_equal "<div><p>Content</p></div>", render(RuntimeLayout).html
        end
      RUBY
      output, status = facet_test(app, path)
      assert status.success?, output
      assert_includes output, "PASS standalone runtime tag"
    end
  end

  def test_mount_rejects_server_only_markup_even_with_an_imported_client_component
    fixture = File.join(__dir__, "fixtures/component_render")
    with_app do |app|
      FileUtils.cp(File.join(fixture, "search_field.rbx"), app)
      FileUtils.cp(File.join(fixture, "query_caption.rb"), app)
      write(app, "blank.client.rbx", <<~RBX)
        class Blank
          def render
            <p>Client</p>
          end
        end
      RBX
      path = "test/components/search_field_test.rb"
      write(app, path, <<~RUBY)
        require_component "search_field.rbx"
        require_component "blank.client.rbx"

        test "render before browser test" do
          assert_equal "query", render(SearchField, "query").field("Search").value
        end

        browser_test "reject server-only markup" do
          mount(SearchField, "query")
        end
      RUBY

      output, status = facet_test(app, path, env: {"SPINEL_DIR" => "/missing-spinel"})
      refute status.success?
      assert_includes output, "PASS render before browser test"
      assert_includes output, "FAIL reject server-only markup: Server markup contains no client component"
    end
  end

  private

  def with_mail_app
    fixture = File.expand_path("fixtures/mail_views", __dir__)
    with_app do |app|
      Dir.glob("**/*", base: fixture).each do |relative|
        source = File.join(fixture, relative)
        write(app, relative.delete_suffix(".fixture"), File.read(source)) if File.file?(source)
      end
      yield app
    end
  end

  def assert_operation_helper_labels(source)
    skip "Set SPINEL_DIR to test native app tests" unless ENV["SPINEL_DIR"]

    with_app do |app|
      %w[first second].each do |label|
        write(app, "test/operations/#{label}_test.rb", source.gsub("LABEL", label.dump))
      end
      output, status = facet_test(app)
      assert status.success?, output
      assert_includes output, "PASS first"
      assert_includes output, "PASS second"
    end
  end

  def with_app
    Dir.mktmpdir("external app ") do |app|
      write(app, "spin.toml", <<~TOML)
        [package]
        name = "app-test-fixture"

        [dependencies]
        facet = { path = #{RUNTIME.dump} }
      TOML
      yield app
    end
  end

  def facet_test(app, *args, env: {})
    Open3.capture2e(env, CLI, "test", *args, chdir: app)
  end

  def write(app, path, source)
    target = File.join(app, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, source)
  end
end
