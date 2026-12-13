# frozen_string_literal: true

require 'json'
require 'net/http'
require 'time'
require_relative 'test_assertions'

module Facet
  # Loads route tests that issue HTTP requests against a running app.
  class TestRoutes
    def initialize(origin, server)
      @origin = origin
      @server = server
    end

    def run(files)
      FacetTest.reset
      files.each { |file| load_route_test(file) }
      FacetTest.success?
    end

    private

    def load_route_test(file)
      origin = @origin
      server = @server
      context = Module.new do
        define_method(:browser_session) { BrowserSession.new(origin) }
        define_method(:with_test_server) { |env: {}, &block| server.with_test_server(env: env, &block) }
      end
      load(file, context)
    end
  end

  # Issues a series of HTTP requests with a shared cookie jar.
  class BrowserSession
    # Exposes the status, headers, and body returned by an app route.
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
      @cookies = CookieJar.new
    end

    def get(path, accept: nil)
      request(Net::HTTP::Get.new(path), accept)
    end

    def post(path, form: {}, accept: nil)
      submission = Net::HTTP::Post.new(path)
      submission['Origin'] = @origin.to_s
      submission.set_form_data(form)
      request(submission, accept)
    end

    private

    def request(request, accept)
      raise ArgumentError, 'Pass an app path starting with /' unless request.path.start_with?('/')

      request['Accept'] = accept == :json ? 'application/json' : accept.to_s if accept
      path = request.path.split('?', 2).first
      cookies = @cookies.header(path)
      request['Cookie'] = cookies unless cookies.empty?
      response = client.request(request)
      remember_cookies(response, path)
      Response.new(response)
    end

    def remember_cookies(response, path)
      now = Time.now
      response.get_fields('Set-Cookie')&.each { |cookie| @cookies.remember(cookie, path, now) }
    end

    def client
      http = Net::HTTP.new(@origin.host, @origin.port, nil)
      http.open_timeout = http.read_timeout = 5
      http.response_body_encoding = Encoding::UTF_8
      http
    end

    # Tracks the expiry and path scope of the app's response cookies.
    class CookieJar
      def initialize
        @cookies = {}
      end

      def header(path)
        now = Time.now
        @cookies.delete_if { |_, (_, expires_at)| expires_at && expires_at <= now }
        @cookies.filter_map do |(name, scope), (value, _)|
          "#{name}=#{value}" if path == scope || path.start_with?(scope.end_with?('/') ? scope : "#{scope}/")
        end.join('; ')
      end

      def remember(cookie, path, now)
        pair, *attributes = cookie.split(/;\s*/)
        name, separator, value = pair.to_s.partition('=')
        attributes = cookie_attributes(attributes)
        return if name.empty? || separator.empty? || attributes.key?('secure')

        key = [name, cookie_path(attributes, path)]
        expires_at = cookie_expiration(attributes, now)
        save(key, value, expires_at, now)
      end

      private

      def cookie_attributes(attributes)
        attributes.to_h do |attribute|
          key, _, setting = attribute.partition('=')
          [key.strip.downcase, setting.strip]
        end
      end

      def cookie_path(attributes, path)
        scope = attributes.fetch('path', '')
        scope = path[0...path.rindex('/')] unless scope.start_with?('/')
        scope.empty? ? '/' : scope
      end

      def save(key, value, expires_at, now)
        if expires_at && expires_at <= now
          @cookies.delete(key)
        else
          @cookies[key] = [value, expires_at]
        end
      end

      def cookie_expiration(attributes, now)
        max_age = attributes['max-age']
        return now + max_age.to_i if max_age&.match?(/\A-?\d+\z/)

        Time.httpdate(attributes['expires']) if attributes['expires']
      rescue ArgumentError
        nil
      end
    end
    private_constant :CookieJar
  end
end
