require "minitest/autorun"
require "open3"
require "openssl"
require "socket"
require "timeout"
require "tmpdir"
require_relative "../framework/build"

class MailSMTPTest < Minitest::Test
  FRAMEWORK = File.expand_path("../framework", __dir__)
  FIXTURE = File.expand_path("fixtures/mail_smtp_delivery.rb", __dir__)
  AUTH = "AUTH PLAIN #{["\0fixture-user\0fixture-password"].pack("m0")}\r\n"
  LOGIN = ["AUTH LOGIN\r\n", "#{["fixture-user"].pack("m0")}\r\n", "#{["fixture-password"].pack("m0")}\r\n"].freeze

  def test_delivery_on_mri
    skip "Set FACET_TEST_SMTP_MRI to test with CRuby and its net-smtp gem" unless ENV["FACET_TEST_SMTP_MRI"]

    check_delivery([RbConfig.ruby, "-I", FRAMEWORK, FIXTURE])
  end

  def test_delivery_on_spinel
    skip "Set SPINEL_DIR for the native SMTP test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-mail-smtp-native") do |app|
      File.write(File.join(app, "spin.toml"), <<~TOML)
        [package]
        name = "facet-mail-smtp-test"
        [dependencies]
        facet = { path = #{FRAMEWORK.dump} }
      TOML
      command = File.join(app, "smtp-test")
      Facet::Build.new(app).compile_operation_test(FIXTURE, command)
      check_delivery([command], auth_rejections: 260)
    end
  end

  def test_default_environment_settings_deliver_over_tls
    Dir.mktmpdir("facet-mail-env") do |directory|
      key = OpenSSL::PKey::EC.generate("prime256v1")
      ca = certificate("Facet SMTP test CA", key, 1)
      ca_file = File.join(directory, "ca.pem")
      File.write(ca_file, ca.to_pem)
      run_session([RbConfig.ruby, "-I", FRAMEWORK, FIXTURE], "implicit_tls",
                  server_context(ca, key, "IP:127.0.0.1"), ca_file, :success, :delivered, from_env: true)
    end
  end

  private

  def check_delivery(command, auth_rejections: 0)
    output, errors, status = capture_client({}, [*command, "configuration"])
    assert status.success?, output + errors

    Dir.mktmpdir("facet-mail-ca") do |directory|
      ca_key = OpenSSL::PKey::EC.generate("prime256v1")
      ca = certificate("Facet SMTP test CA", ca_key, 1)
      ca_file = File.join(directory, "ca.pem")
      other_key = OpenSSL::PKey::EC.generate("prime256v1")
      other = certificate("Another test CA", other_key, 3)
      File.write(ca_file, "# App-provided trust anchors\n#{other.to_pem}#{ca.to_pem}")
      trusted = server_context(ca, ca_key, "IP:127.0.0.1")
      wrong_name = server_context(ca, ca_key, "DNS:wrong.example.test")

      [nil, "implicit_tls"].each do |mode|
        [trusted, wrong_name].each do |context|
          outcome = context == trusted ? :delivered : :permanent
          run_session(command, mode, context, ca_file, :success, outcome)
        end
        run_session(command, mode, trusted, nil, :success, :permanent)
      end
      run_session(command, nil, trusted, nil, :login, :delivered, system_ca: ca_file)
      run_session(command, nil, trusted, ca_file, :missing_starttls, :permanent)
      run_session(command, "implicit_tls", trusted, ca_file, :stall_tls, :temporary)
      [nil, "implicit_tls"].each do |mode|
        run_session(command, mode, trusted, ca_file, :close_tls, :temporary)
        run_session(command, mode, trusted, ca_file, :invalid_tls, :permanent)
      end
      run_session(command, nil, trusted, ca_file, :stall_greeting, :temporary)
      run_session(command, "plain", nil, nil, :success, :delivered)
      run_session(command, nil, trusted, ca_file, :accepted_disconnect, :delivered)
      run_session(command, nil, trusted, ca_file, :auth_rejected, :permanent, 535)
      run_session(command, nil, trusted, ca_file, :data_rejected, :temporary, 451)
      run_session(command, nil, trusted, ca_file, :message_rejected, :permanent, 550)
      run_session(command, nil, trusted, ca_file, :message_disconnected, :uncertain)
      run_session(command, nil, trusted, ca_file, :message_abrupt_disconnect, :uncertain)
      if auth_rejections.positive?
        run_session(command, "implicit_tls", trusted, ca_file, :success, :delivered, auth_rejections: auth_rejections)
      end
      run_session(command, nil, trusted, ca_file, :unexpected_reply, :uncertain, 221)
      run_session(command, nil, trusted, ca_file, :malformed_positive_reply, :uncertain)
    end
  end

  def certificate(name, key, serial, issuer: nil, issuer_key: key, san: nil)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = serial
    cert.subject = OpenSSL::X509::Name.new([["CN", name]])
    cert.issuer = issuer ? issuer.subject : cert.subject
    cert.public_key = key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 600
    extensions = OpenSSL::X509::ExtensionFactory.new(cert, issuer || cert)
    cert.add_extension(extensions.create_extension("basicConstraints", san ? "CA:FALSE" : "CA:TRUE", true))
    cert.add_extension(extensions.create_extension("subjectAltName", san)) if san
    cert.sign(issuer_key, OpenSSL::Digest.new("SHA256"))
    cert
  end

  def server_context(ca, ca_key, san)
    key = OpenSSL::PKey::EC.generate("prime256v1")
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate("Facet SMTP test leaf", key, 2, issuer: ca, issuer_key: ca_key, san: san)
    context.key = key
    context
  end

  def run_session(command, mode, context, ca_file, behavior, outcome, reply = nil,
      system_ca: nil, auth_rejections: 0, from_env: false)
    transcript = []
    received = nil
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      begin
        auth_rejections.times { serve_smtp(server.accept, mode, context, :auth_rejected, transcript) }
        received = serve_smtp(server.accept, mode, context, behavior, transcript)
      rescue EOFError, IOError, SystemCallError, OpenSSL::SSL::SSLError
        # A client that rejects the handshake or times out closes the connection.
      end
    end
    env = {
      "FACET_ENV" => "test", "SMTP_TEST_MODE" => mode, "SMTP_TEST_CA" => ca_file,
      "SMTP_TEST_HOST" => "127.0.0.1", "SMTP_TEST_PORT" => server.addr[1].to_s,
      "SSL_CERT_FILE" => system_ca, "SSL_CERT_DIR" => nil,
      "SMTP_TEST_LOGIN" => (behavior == :login ? "1" : nil),
      "SMTP_TEST_REJECTIONS" => auth_rejections.to_s,
      "SMTP_TEST_FROM_ENV" => (from_env ? "1" : nil),
      "SMTP_HOST" => "127.0.0.1", "SMTP_PORT" => server.addr[1].to_s,
      "SMTP_MODE" => mode, "SMTP_CA_FILE" => ca_file,
      "SMTP_USERNAME" => "fixture-user", "SMTP_PASSWORD" => "fixture-password"
    }
    output, errors, status = capture_client(env, command, timeout: auth_rejections.positive? ? 45 : 10)
    server.close
    Timeout.timeout(5) { thread.value }
    description = "#{mode || "default STARTTLS"} #{behavior} #{outcome}"
    if outcome == :delivered
      assert status.success?, "#{description}: #{output}#{errors}"
      assert_equal output, received, description
    else
      refute status.success?, description
      assert_equal "#{outcome}/#{reply}\n", output.lines.first, "#{description}: #{output}#{errors}"
      refute_match(/fixture-password|fixture-user|recipient@example|private remote reply/i, output + errors)
    end

    auth = transcript.select { |line, _| line.start_with?("AUTH ") || LOGIN.include?(line) }
    if mode == "plain" || (!reply && outcome != :delivered && outcome != :uncertain)
      assert_empty auth, description
      refute transcript.any? { |line, _| line.start_with?("MAIL ") } if outcome != :delivered
    elsif behavior == :login
      assert_equal LOGIN.map { |line| [line, true] }, auth, description
    else
      assert_equal [[AUTH, true]] * (auth_rejections + 1), auth, description
    end
  ensure
    server.close if server && !server.closed?
    thread&.kill&.join
  end

  def capture_client(env, command, timeout: 10)
    Open3.popen3(env, *command) do |input, output, errors, process|
      input.close
      stdout = Thread.new { output.binmode.read }
      stderr = Thread.new { errors.binmode.read }
      begin
        Timeout.timeout(timeout) { [stdout.value, stderr.value, process.value] }
      ensure
        Process.kill("KILL", process.pid) if process.alive?
      end
    end
  end

  def serve_smtp(socket, mode, context, behavior, transcript)
    if [:stall_tls, :stall_greeting].include?(behavior)
      socket.read
      return
    end
    upgrade = lambda do
      if [:close_tls, :invalid_tls].include?(behavior)
        header = socket.read(5)
        raise EOFError unless header && header.bytesize == 5
        record_type, _, length = header.unpack("Cnn")
        assert_equal 22, record_type, "Expected TLS handshake record"
        raise EOFError unless socket.read(length)&.bytesize == length
        socket.write("not a TLS response\r\n") if behavior == :invalid_tls
        raise EOFError
      end
      socket = OpenSSL::SSL::SSLSocket.new(socket, context)
      socket.sync_close = true
      socket.accept
    end
    expect = lambda do |prefix, response|
      line = socket.gets
      raise EOFError unless line
      transcript << [line, socket.is_a?(OpenSSL::SSL::SSLSocket)]
      assert line.start_with?(prefix), "Unexpected SMTP command for #{prefix}"
      socket.write(response) if response
    end

    upgrade.call if mode == "implicit_tls"
    socket.write("220 fixture SMTP\r\n")
    if mode.nil?
      if behavior == :missing_starttls
        expect.call("EHLO ", "250-fixture\r\n250 AUTH PLAIN\r\n")
        expect.call("AUTH ", nil)
        return
      end
      expect.call("EHLO ", "250-fixture\r\n250 STARTTLS\r\n")
      expect.call("STARTTLS\r\n", "220 continue\r\n")
      upgrade.call
    end
    expect.call("EHLO ", "250-fixture\r\n250 AUTH PLAIN LOGIN\r\n")
    if behavior == :login
      expect.call(LOGIN[0], "334 VXNlcm5hbWU6\r\n")
      expect.call(LOGIN[1], "334 UGFzc3dvcmQ6\r\n")
      expect.call(LOGIN[2], "235 authenticated\r\n")
    elsif mode != "plain"
      expect.call(AUTH, behavior == :auth_rejected ? "535 private remote reply\r\n" : "235 authenticated\r\n")
      return if behavior == :auth_rejected
    end
    expect.call("MAIL FROM:<sender@example.test>\r\n", "250 sender OK\r\n")
    expect.call("RCPT TO:<recipient@example.test>\r\n", "250 recipient OK\r\n")
    expect.call("RCPT TO:<second@example.test>\r\n", "250 recipient OK\r\n")
    expect.call("DATA\r\n", behavior == :data_rejected ? "451 private remote reply\r\n" : "354 continue\r\n")
    return if behavior == :data_rejected

    message = +""
    while (line = socket.gets)
      break if line == ".\r\n"
      message << line.sub(/\A\.\./, ".")
    end
    return if behavior == :message_disconnected
    if behavior == :message_abrupt_disconnect
      socket.to_io.close
      return
    end
    if behavior == :message_rejected
      socket.write("550 private remote reply\r\n")
      return
    end
    case behavior
    when :unexpected_reply
      socket.write("221 private remote reply\r\n")
    when :malformed_positive_reply
      socket.write("250private remote reply\r\n")
    else
      socket.write("250 queued\r\n")
    end
    expect.call("QUIT\r\n", "221 goodbye\r\n") unless behavior == :accepted_disconnect
    message
  ensure
    socket&.close
  end
end
