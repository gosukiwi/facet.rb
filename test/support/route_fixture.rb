require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

module RouteFixture
  FRAMEWORK = File.expand_path("../../framework", __dir__)
  DISPATCH = <<~'RUBY'
    require "json"
    require "facet"

    # Let the generated entry point call into the route table without opening a socket.
    module HTTP
      def self.run(build, _port, slot, _dev_version = nil)
        method, path, fields, accept, cookie = JSON.parse(ENV.fetch("ROUTE_REQUEST"))
        origin = "http://localhost"
        body = URI.encode_www_form(fields)
        if HTTP::RequestHead::WRITE_METHODS.include?(method)
          headers = "\r\nOrigin: #{origin}\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}"
        else
          path += "?#{body}" unless body.empty?
          body = ""
        end
        head = HTTP::RequestHead.new("#{method} #{path} HTTP/1.1\r\nHost: localhost\r\nAccept: #{accept}\r\nCookie: #{cookie}#{headers}", origin, "localhost")
        response = head.error || HTTP.dispatch(head, body, build, slot, "")
        if ENV["SERIALIZE_RESPONSE"]
          response = response.with_cookie("theme=dark").with_session_cookie("session=abc").no_store
          response = HTTP.with_live_reload(response, "dev")
          puts JSON.generate(HTTP.response_head(response, false))
          return
        end
        puts JSON.generate([response.code, response.type, response.body, response.location, response.session_cookie, response.cache_control])
      end
    end

    $PROGRAM_NAME = ARGV.shift
    load $PROGRAM_NAME
  RUBY

  def setup
    @root = Dir.mktmpdir("facet-routes")
    FileUtils.mkdir_p(File.join(@root, "build"))
    write("application.rb", <<~RUBY)
      Application = Facet::Application.new(operations: ->(_services) { "repository" })
    RUBY
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def write(relative_path, source)
    path = File.join(@root, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, source)
  end

  def page(path, name, markup)
    write(path, <<~RUBY)
      module #{name}
        def self.render(request)
          #{markup}
        end
      end
    RUBY
  end

  def layout(path, name, tag)
    write(path, <<~RUBY)
      module #{name}
        def self.render(content, _request)
          <#{tag}>{content}</#{tag}>
        end
      end
    RUBY
  end

  def build(root = @root)
    Open3.capture2e(RbConfig.ruby, File.join(FRAMEWORK, "build", "routes.rb"), root)
  end

  def build!(root = @root)
    output, status = build(root)
    assert status.success?, output
  end

  def dispatch(method, path, form = {}, root: @root, accept: "", serialize: false, cookie: "", base_path: nil)
    env = {"ROUTE_REQUEST" => JSON.generate([method, path, form, accept, cookie])}
    env["SERIALIZE_RESPONSE"] = "1" if serialize
    env["FACET_BASE_PATH"] = base_path if base_path
    output, status = Open3.capture2e(env, RbConfig.ruby, "-I", FRAMEWORK, "-e", DISPATCH, File.join(root, "build", "server.rb"))
    assert status.success?, output
    JSON.parse(output)
  end
end
