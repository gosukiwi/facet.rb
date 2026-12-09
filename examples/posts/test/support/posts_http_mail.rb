# frozen_string_literal: false

require_relative 'posts_smtp_relay'

# Runs mail workers and a test SMTP relay for HTTP integration tests.
module PostsHTTPMail
  include PostsSMTPRelay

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

  def with_welcome_worker(env, *args, &block)
    env = { 'FACET_WORKER' => nil, 'FACET_JOBS_POLL_SECONDS' => '0.05' }.merge(env)
    Open3.popen2e(env, PostsHTTPServer::SERVER, 'worker', *args) do |input, output, worker|
      input.close
      run_worker(output, worker, &block)
    end
  end

  def run_worker(output, worker)
    yield
  rescue Timeout::Error
    report_worker_timeout(output)
  ensure
    stop_worker(worker)
  end

  def report_worker_timeout(output)
    details = output.read_nonblock(4096, exception: false)
    rows = query(@database, 'SELECT status, attempt, last_error FROM facet_jobs')
    flunk "Welcome worker timed out. Jobs: #{rows.inspect}. Output: #{details if details.is_a?(String)}"
  end

  def stop_worker(worker)
    return unless worker.alive?

    Process.kill('TERM', worker.pid)
    return if worker.join(3)

    Process.kill('KILL', worker.pid)
    worker.join
  end

  def receive_welcome(relay, recipient, result)
    socket = relay.accept
    smtp_handshake(socket, recipient)
    message = read_smtp_message(socket)
    socket.write("#{result}\r\n")
    socket.write("221 Goodbye\r\n") if socket.gets == "QUIT\r\n"
    message
  ensure
    socket&.close
  end

  def smtp_handshake(socket, recipient)
    socket.write("220 Posts SMTP test\r\n")
    commands = [['EHLO ', '250 localhost'], ["MAIL FROM:<#{PostsHTTPServer::MAIL_FROM}>\r\n", '250 Sender OK'],
                ["RCPT TO:<#{recipient}>\r\n", '250 Recipient OK'], ["DATA\r\n", '354 Send message']]
    commands.each do |command, reply|
      assert socket.gets&.start_with?(command), "Expected SMTP command #{command.chomp}"
      socket.write("#{reply}\r\n")
    end
  end

  def read_smtp_message(socket)
    message = +''
    while (line = socket.gets) != ".\r\n"
      raise EOFError, 'SMTP connection closed before the end of DATA' unless line

      message << line
    end
    message
  end
end
