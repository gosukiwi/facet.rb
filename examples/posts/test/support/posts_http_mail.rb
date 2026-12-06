# frozen_string_literal: false

# Runs mail workers and a test SMTP relay for HTTP integration tests.
module PostsHTTPMail
  private

  def query(database, sql)
    return PG.connect(database) { |connection| connection.exec(sql).values } if ENV['FACET_TEST_PG_URL']

    db = SQLite3::Database.new(database)
    db.busy_timeout = 1_000
    db.execute(sql).map { |row| row.map(&:to_s) }
  ensure
    db&.close
  end

  def queued_welcome
    rows = query(@database, 'SELECT name, status, attempt, arguments_json FROM facet_jobs')
    assert_equal 1, rows.length
    name, status, attempt, arguments = rows.first
    assert_equal ['authors.welcome', 'queued', '0'], [name, status, attempt]
    JSON.parse(arguments)
  end

  def wait_for_welcome_delivery(attempt)
    Timeout.timeout(6) do
      sleep(0.05) until query(@database, 'SELECT status, attempt FROM facet_jobs') == [['succeeded', attempt.to_s]]
    end
  end

  def with_welcome_worker(env, *args)
    env = { 'FACET_WORKER' => nil, 'FACET_JOBS_POLL_SECONDS' => '0.05' }.merge(env)
    Open3.popen2e(env, PostsHTTPServer::SERVER, 'worker', *args) do |input, output, worker|
      input.close
      begin
        yield
      rescue Timeout::Error
        details = output.read_nonblock(4096, exception: false)
        rows = query(@database, 'SELECT status, attempt, last_error FROM facet_jobs')
        flunk "Welcome worker timed out. Jobs: #{rows.inspect}. Output: #{details if details.is_a?(String)}"
      ensure
        if worker.alive?
          Process.kill('TERM', worker.pid)
          unless worker.join(3)
            Process.kill('KILL', worker.pid)
            worker.join
          end
        end
      end
    end
  end

  def receive_welcome(relay, recipient, result)
    socket = relay.accept
    socket.write("220 Posts SMTP test\r\n")
    [
      ['EHLO ', '250 localhost'],
      ["MAIL FROM:<#{PostsHTTPServer::MAIL_FROM}>\r\n", '250 Sender OK'],
      ["RCPT TO:<#{recipient}>\r\n", '250 Recipient OK'],
      ["DATA\r\n", '354 Send message']
    ].each do |command, reply|
      assert socket.gets&.start_with?(command), "Expected SMTP command #{command.chomp}"
      socket.write("#{reply}\r\n")
    end
    message = +''
    while (line = socket.gets) != ".\r\n"
      raise EOFError, 'SMTP connection closed before the end of DATA' unless line

      message << line
    end
    socket.write("#{result}\r\n")
    socket.write("221 Goodbye\r\n") if socket.gets == "QUIT\r\n"
    message
  ensure
    socket&.close
  end
end
