require "json"
require "net/http"
require_relative "test_assertions"

module Facet
  class TestRoutes
    def initialize(origin)
      @origin = origin
    end

    def run(files)
      FacetTest.reset
      files.each do |file|
        origin = @origin
        context = Module.new do
          define_method(:browser_session) { BrowserSession.new(origin) }
        end
        load(file, context)
      end
      FacetTest.success?
    end
  end

  class BrowserSession
    class Response
      def initialize(response)
        @response = response
      end

      def status
        @response.code.to_i
      end

      def body
        @response.body.to_s
      end

      def json
        JSON.parse(body)
      end
    end

    def initialize(origin)
      @origin = URI(origin)
      @cookies = {}
    end

    def get(path, accept: nil)
      request(Net::HTTP::Get.new(path), accept)
    end

    def post(path, form: {}, accept: nil)
      submission = Net::HTTP::Post.new(path)
      submission["Origin"] = @origin.to_s
      submission.set_form_data(form)
      request(submission, accept)
    end

    private

    def request(request, accept)
      raise ArgumentError, "Pass an app path starting with /" unless request.path.start_with?("/")

      request["Accept"] = accept == :json ? "application/json" : accept.to_s if accept
      path = request.path.split("?", 2).first
      cookies = @cookies.filter_map do |(name, scope), value|
        "#{name}=#{value}" if path == scope || path.start_with?(scope.end_with?("/") ? scope : scope + "/")
      end
      request["Cookie"] = cookies.join("; ") unless cookies.empty?
      http = Net::HTTP.new(@origin.host, @origin.port, nil)
      http.open_timeout = http.read_timeout = 5
      http.response_body_encoding = Encoding::UTF_8
      response = http.request(request)
      response.get_fields("Set-Cookie")&.each { |cookie| remember_cookie(cookie, path) }
      Response.new(response)
    end

    def remember_cookie(cookie, path)
      pair, *attributes = cookie.split(/;\s*/)
      name, separator, value = pair.to_s.partition("=")
      attributes = attributes.to_h do |attribute|
        key, _, setting = attribute.partition("=")
        [key.downcase, setting]
      end
      return if name.empty? || separator.empty? || attributes.key?("secure")

      scope = attributes.fetch("path", "")
      scope = path[0...path.rindex("/")] unless scope.start_with?("/")
      key = [name, scope.empty? ? "/" : scope]
      if attributes["max-age"] && attributes["max-age"].to_i <= 0
        @cookies.delete(key)
      else
        @cookies[key] = value
      end
    end
  end
end
