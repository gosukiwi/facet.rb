require 'minitest/autorun'
require 'time'
require 'tmpdir'
$LOAD_PATH.unshift(File.expand_path('../framework', __dir__))
require 'facet/mail'
require 'facet/mail/smtp'

class MailTest < Minitest::Test
  def test_mailer_delivers_an_arbitrary_message
    delivery = Facet::Mail::MemoryDelivery.new
    mailer = Facet::Mail::Mailer.new(from: "posts@example.org", delivery: delivery)
    result = mailer.deliver(to: "reader@example.org", subject: "News", text: "Update",
                   html: "<p>Update</p>", message_id: "<news.1@example.org>")
    message = delivery.messages.fetch(0)
    assert_same message, result
    assert_equal "posts@example.org", message.from
    assert_equal ["reader@example.org"], message.to
    assert_equal "News", message.subject
    assert_equal "Update", message.text
    assert_equal "<p>Update</p>", message.html
    assert_equal "<news.1@example.org>", message.message_id
    Dir.mktmpdir do |directory|
      file_mailer = Facet::Mail::Mailer.new(from: "posts@example.org", delivery: Facet::Mail::FileDelivery.new(directory))
      path = file_mailer.deliver(to: "reader@example.org", subject: "News", text: "Update")
      assert File.file?(path)
    end
  end

  def test_plain_email_has_standard_headers_and_a_utf8_body
    email = build_message(to: 'reader@example.com', text: "Café\n. hello\rbye\r\n")
    headers, body = email.to_eml.split("\r\n\r\n", 2)

    assert_equal ['reader@example.com'], email.to
    assert_includes headers, "From: team+mail@example.com\r\n"
    assert_includes headers, "To: reader@example.com\r\n"
    assert_includes headers, "Subject: Thanks\r\n"
    assert_includes headers, "Message-ID: #{email.message_id}\r\n"
    assert_match(/\A<[a-z0-9]+@example\.com>\z/, email.message_id)
    date = headers[/^Date: ([^\r]+)/, 1]
    assert_in_delta Time.now.to_i, Time.rfc2822(date).to_i, 10
    assert_includes headers, "MIME-Version: 1.0\r\n"
    assert_includes headers, "Content-Type: text/plain; charset=UTF-8\r\n"
    assert_includes headers, 'Content-Transfer-Encoding: base64'
    assert_equal "Café\r\n. hello\r\nbye\r\n", decode_body(body)
    refute_match(/(?<!\r)\n|\r(?!\n)/, email.to_eml)
    assert email.to_eml.end_with?("\r\n")
  end

  def test_alternatives_encode_long_unicode_subject_and_wrap_body
    subject = ' Café ☕ résumé ' * 18
    text = 'Plain café ' * 35
    html = '<p>Salut ☕</p>'
    email = build_message(subject: subject, text: text, html: html)
    headers, body = email.to_eml.split("\r\n\r\n", 2)
    encoded_subject = headers[/^Subject: ([^\r]+(?:\r\n [^\r]+)*)/, 1]
    words = encoded_subject.split
    assert words.all? { |word| word.bytesize <= 75 }
    decoded_chunks = words.map do |word|
      assert_match(/\A=\?UTF-8\?B\?[A-Za-z0-9+\/=]+\?=\z/, word)
      word.delete_prefix('=?UTF-8?B?').delete_suffix('?=').unpack1('m0').force_encoding(Encoding::UTF_8)
    end
    assert decoded_chunks.all?(&:valid_encoding?)
    assert_equal subject, decoded_chunks.join

    boundary = headers[/multipart\/alternative;\s+boundary="([^"]+)"/, 1]
    refute_nil boundary
    preamble, plain_part, html_part, ending = body.split("--#{boundary}")
    assert_empty preamble
    assert_equal "--\r\n", ending
    assert_part plain_part, 'plain', text
    assert_part html_part, 'html', html
  end

  def test_empty_alternatives_keep_a_separator_before_each_boundary
    eml = build_message(text: '', html: '').to_eml

    assert_equal 2, eml.scan("Content-Transfer-Encoding: base64\r\n\r\n\r\n--").size
  end

  def test_rejects_invalid_addresses_subjects_message_ids_and_bodies
    ['A Person <x@example.com>', '<x@example.com>', 'x@example.com SIZE=1',
     'a@example.net,b@example.net', 'x@a..net', 'x..y@a.net', 'x@-a.net',
     "x@example.net\r\nBcc: y@example.net", '☕@example.com'].each do |address|
      assert_raises(ArgumentError) { build_message(from: address) }
      assert_raises(ArgumentError) { build_message(to: [address]) }
    end
    [[], nil, [nil]].each { |recipients| assert_raises(ArgumentError) { build_message(to: recipients) } }
    ["hello\r\nX-Evil: yes", "before\nafter", "before\rafter", "before\0after", "before\tafter",
     "before\u0085after", "before\u2028after", "\xFF".dup.force_encoding(Encoding::UTF_8), nil].each do |subject|
      assert_raises(ArgumentError) { build_message(subject: subject) }
    end
    ['custom@example.com', '<custom>', '<custom@example.com> ', "<custom@example.com>\r\nX-Evil: yes"].each do |message_id|
      assert_raises(ArgumentError) { build_message(message_id: message_id) }
    end
    [nil, 1, "\xFF".dup.force_encoding(Encoding::UTF_8)].each do |body|
      assert_raises(ArgumentError) { build_message(text: body) }
    end
    assert_raises(ArgumentError) { build_message(html: 123) }
    assert_empty build_message(text: '').text
  end

  def test_wire_message_remains_stable_and_uses_the_supplied_message_id
    subject = +'Thanks'
    recipients = [+'reader@example.com', +'another@example.com']
    identifier = +'<facet.123@example.com>'
    email = build_message(to: recipients, subject: subject, html: '<b>hi</b>', message_id: identifier)
    eml = email.to_eml

    subject.replace('Changed')
    recipients.first.replace('other@example.com')
    recipients.clear
    identifier.replace('<different@example.com>')

    assert_equal 'Thanks', email.subject
    assert_equal ['reader@example.com', 'another@example.com'], email.to
    assert_equal '<facet.123@example.com>', email.message_id
    assert_includes eml, "To: reader@example.com,\r\n another@example.com\r\n"
    assert_equal eml, email.to_eml
    refute_equal build_message.message_id, build_message.message_id
  end

  def test_deliveries_capture_or_write_the_same_wire_message
    email = build_message(message_id: '</outside@example.com>')
    memory = Facet::Mail::MemoryDelivery.new
    memory.deliver(email)
    assert_equal [email], memory.messages

    Dir.mktmpdir do |directory|
      delivery = Facet::Mail::FileDelivery.new(directory)
      first = delivery.deliver(email)
      second = delivery.deliver(email)
      refute_equal first, second
      [first, second].each do |path|
        assert_equal directory, File.dirname(path)
        assert_equal '.eml', File.extname(path)
        assert_equal 0o600, File.stat(path).mode & 0o777
        assert_equal email.to_eml, File.binread(path)
      end
    end
  end

  def test_captured_message_cannot_be_changed_through_its_instance_variables
    email = build_message(html: '<p>Hello</p>')
    delivery = Facet::Mail::MemoryDelivery.new
    delivery.deliver(email)
    captured = delivery.messages.first
    wire = captured.to_eml

    assert_raises(FrozenError) { captured.instance_variable_set(:@subject, 'Changed') }
    assert_equal wire, captured.to_eml
  end

  def test_previews_remove_incomplete_writes
    email = build_message
    Dir.mktmpdir do |directory|
      existing = File.join(directory, 'existing.eml')
      File.binwrite(existing, 'keep me')
      delivery = Facet::Mail::FileDelivery.new(directory)

      [:write, :size].each do |failed_method|
        with_short_preview_file(failed_method) do
          assert_raises(IOError) { delivery.deliver(email) }
        end
        assert_equal ['existing.eml'], Dir.children(directory)
        assert_equal 'keep me', File.binread(existing)
      end
    end
  end

  def test_smtp_delivery_from_env_uses_injected_env_for_plain_environment_check
    original_facet_env = ENV["FACET_ENV"]

    ENV["FACET_ENV"] = "test"
    error = assert_raises(ArgumentError) do
      Facet::Mail::SMTPDelivery.from_env(
        env: Facet::Environment.new({ "SMTP_HOST" => "127.0.0.1", "SMTP_MODE" => "plain", "FACET_ENV" => "production" })
      )
    end
    assert_equal "Plain SMTP is available only in development and test", error.message

    ENV["FACET_ENV"] = "production"
    delivery = Facet::Mail::SMTPDelivery.from_env(
      env: Facet::Environment.new({ "SMTP_HOST" => "127.0.0.1", "SMTP_MODE" => "plain", "FACET_ENV" => "test" })
    )
    assert_instance_of Facet::Mail::SMTPDelivery, delivery
  ensure
    if original_facet_env.nil?
      ENV.delete("FACET_ENV")
    else
      ENV["FACET_ENV"] = original_facet_env
    end
  end

  private

  def with_short_preview_file(failed_method)
    open = File.method(:open)
    File.define_singleton_method(:open) do |*args, &block|
      open.call(*args) do |file|
        case failed_method
        when :write
          write = file.method(:write)
          file.define_singleton_method(:write) { |content| write.call(content.byteslice(0, content.bytesize - 1)) }
        when :size
          file.define_singleton_method(:size) { 0 }
        end
        block.call(file)
      end
    end
    yield
  ensure
    File.define_singleton_method(:open, open)
  end

  def build_message(from: 'team+mail@example.com', to: ['reader@example.com'], subject: 'Thanks', text: 'Hello',
              html: nil, message_id: nil)
    Facet::Mail::Message.new(from: from, to: to, subject: subject, text: text, html: html, message_id: message_id)
  end

  def decode_body(body)
    body.delete("\r\n").unpack1('m0').force_encoding(Encoding::UTF_8)
  end

  def assert_part(part, type, content)
    headers, body = part.delete_prefix("\r\n").split("\r\n\r\n", 2)
    assert_equal "Content-Type: text/#{type}; charset=UTF-8\r\nContent-Transfer-Encoding: base64", headers
    assert body.split("\r\n").all? { |line| line.bytesize <= 76 }
    assert_equal content, decode_body(body)
  end
end
