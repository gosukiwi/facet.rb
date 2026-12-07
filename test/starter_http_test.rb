# frozen_string_literal: true

require 'minitest/autorun'
require 'net/http'
require 'open3'
require 'socket'
require 'timeout'
require 'tmpdir'

class StarterHTTPTest < Minitest::Test
  FACET = File.expand_path('../bin/facet', __dir__)

  def test_generated_sqlite_app_from_welcome_through_notes_crud
    skip 'Set SPINEL_DIR for the native starter test' unless ENV['SPINEL_DIR']

    Dir.mktmpdir('facet-starter-http') do |directory|
      output, status = Open3.capture2e(FACET, 'new', 'my-notes', stdin_data: "\n", chdir: directory)
      assert status.success?, output
      app = File.join(directory, 'my-notes')
      env = { 'FACET_DATABASE' => nil, 'FACET_ENV' => nil, 'FACET_BASE_PATH' => nil, 'FACET_ENV_FILE' => nil,
              'FACET_ORIGIN' => nil, 'FACET_BIND' => nil }
      output, status = Open3.capture2e(env, FACET, 'build', chdir: app)
      assert status.success?, output

      port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }
      origin = "http://127.0.0.1:#{port}"
      log = File.join(directory, 'server.log')
      pid = Process.spawn(env, File.join(app, 'build/server'), port.to_s, chdir: app,
                          out: log, err: [:child, :out], pgroup: true)
      begin
        Timeout.timeout(15) do
          sleep 0.01 until File.read(log).include?("Facet.rb at #{origin}") || Process.waitpid(pid, Process::WNOHANG)
          assert_includes File.read(log), "Facet.rb at #{origin}"
        end
        home = get(port, '/')
        assert_equal '200', home.code
        assert_includes home.body, 'Welcome to Facet!'
        assert_includes home.body, 'facet migrate'
        assert_includes home.body, 'SQLite connected'
        assert_includes home.body, 'my-notes'
        assert File.exist?(File.join(app, 'development.sqlite3'))

        setup = get(port, '/notes')
        assert_equal '200', setup.code
        assert_includes setup.body, 'facet migrate'
        refute_includes setup.body, '<form'

        output, status = Open3.capture2e(env, FACET, 'migrate', chdir: app)
        assert status.success?, output
        assert_includes get(port, '/notes').body, 'No notes yet'

        invalid = post(port, '/notes', 'title' => '', 'body' => 'Keep this body')
        assert_equal '422', invalid.code
        assert_includes invalid.body, 'Enter a title.'
        assert_includes invalid.body, 'Keep this body'
        created = post(port, '/notes', 'title' => 'First note', 'body' => 'Original body')
        assert_equal ['303', '/notes'], [created.code, created['location']]
        assert_includes get(port, '/notes').body, 'First note'
        edit = get(port, '/notes/1')
        assert_equal '200', edit.code
        assert_includes edit.body, 'Original body'
        invalid_edit = post(port, '/notes/1', 'title' => 'Changed title', 'body' => '')
        assert_equal '422', invalid_edit.code
        assert_includes invalid_edit.body, 'Changed title'
        changed = post(port, '/notes/1', 'title' => 'Changed title', 'body' => 'Changed body')
        assert_equal ['303', '/notes'], [changed.code, changed['location']]
        assert_includes get(port, '/notes').body, 'Changed title'
        assert_includes get(port, '/notes/1').body, 'Changed body'
        deleted = post(port, '/notes/1/delete', {})
        assert_equal ['303', '/notes'], [deleted.code, deleted['location']]
        refute_includes get(port, '/notes').body, 'Changed title'
        assert_equal '404', get(port, '/notes/1').code
        assert_equal '404', get(port, '/notes/invalid').code
        assert_equal '404', post(port, '/notes/1/delete', {}).code
        assert_equal '303', post(port, '/notes', 'title' => 'Replacement', 'body' => 'Safe').code
        assert_equal '404', get(port, '/notes/1').code
        assert_equal '404', post(port, '/notes/1', 'title' => 'Hijacked', 'body' => 'Changed').code
        assert_equal '404', post(port, '/notes/1', 'title' => '', 'body' => '').code
        assert_equal '404', post(port, '/notes/1/delete', {}).code
        assert_includes get(port, '/notes').body, 'Replacement'
      ensure
        Process.kill('TERM', pid) rescue nil
        begin
          Timeout.timeout(5) { Process.waitpid(pid) }
        rescue Timeout::Error
          Process.kill('KILL', -pid) rescue nil
          Process.waitpid(pid) rescue nil
        rescue Errno::ECHILD
          nil
        end
      end
    end
  end

  private

  def get(port, path)
    Net::HTTP.new('127.0.0.1', port, nil).get(path)
  end

  def post(port, path, fields)
    request = Net::HTTP::Post.new(path, 'Origin' => "http://127.0.0.1:#{port}")
    request.set_form_data(fields)
    Net::HTTP.new('127.0.0.1', port, nil).request(request)
  end
end
