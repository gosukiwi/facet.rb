require "facet/mail/smtp"
require "facet/mail/configuration"

def reject_configuration(**options)
  Facet::Mail::SMTPDelivery.new(**options)
  raise "Accepted invalid SMTP configuration"
rescue ArgumentError
  nil
end

def check_configuration
  [nil, "development", "test"].each do |environment|
    if environment
      ENV["FACET_ENV"] = environment
    else
      ENV.delete("FACET_ENV")
    end
    ["127.0.0.1", "::1"].each do |host|
      Facet::Mail::SMTPDelivery.new(host: host, mode: :plain)
    end
  end
  ["localhost", "127.0.0.2", "192.0.2.1", "127.0.0.1."].each do |host|
    reject_configuration(host: host, mode: :plain)
  end
  reject_configuration(host: "127.0.0.1", mode: :plain, username: "user", password: "password")
  reject_configuration(host: "127.0.0.1", mode: :plain, ca_file: "ca.pem")
  delivery = Facet::Mail::SMTPDelivery.new(host: "127.0.0.1", mode: :plain)
  ENV["FACET_ENV"] = "production"
  reject_configuration(host: "127.0.0.1", mode: :plain)
  begin
    delivery.deliver(nil)
    raise "Accepted plain SMTP in production"
  rescue ArgumentError
    nil
  end

  [0, -1, Float::INFINITY, Float::NAN, "5", nil].each do |value|
    reject_configuration(host: "localhost", open_timeout: value)
    reject_configuration(host: "localhost", read_timeout: value)
  end
  reject_configuration(host: "localhost", username: "user")
  reject_configuration(host: "localhost", password: "password")
  reject_configuration(host: "localhost", username: "", password: "password")
end

if ARGV.first == "configuration"
  check_configuration
  exit
end

message = Facet::Mail::Message.new(
  from: "sender@example.test", to: ["recipient@example.test", "second@example.test"],
  subject: "SMTP fixture", text: "Mail body — delivered\n", html: "<p>Mail body</p>",
  message_id: "<fixture@example.test>"
)

mode = ENV["SMTP_TEST_MODE"]
options = { host: ENV["SMTP_TEST_HOST"], port: ENV["SMTP_TEST_PORT"].to_i,
  ca_file: ENV["SMTP_TEST_CA"], open_timeout: 0.5, read_timeout: 0.5 }
options[:mode] = mode.to_sym if mode
if mode != "plain"
  options[:username] = "fixture-user"
  options[:password] = "fixture-password"
  options[:auth] = :login if ENV["SMTP_TEST_LOGIN"]
end

begin
  if ENV["SMTP_TEST_FROM_ENV"] == "factory"
    settings = {"APP_MAIL_MODE" => "smtp", "APP_MAIL_FROM" => "sender@example.test",
                "RELAY_HOST" => ENV["SMTP_TEST_HOST"], "RELAY_PORT" => ENV["SMTP_TEST_PORT"],
                "RELAY_MODE" => ENV["SMTP_TEST_MODE"], "RELAY_CA_FILE" => ENV["SMTP_TEST_CA"],
                "RELAY_USERNAME" => "fixture-user", "RELAY_PASSWORD" => "fixture-password"}
    mailer = Facet::Mail.from_env(environment: Facet::Environment.new(settings),
                                 prefix: "APP_MAIL_", smtp_prefix: "RELAY_")
    message = mailer.deliver(to: message.to, subject: message.subject, text: message.text,
                             html: message.html, message_id: message.message_id)
  else
    delivery = if ENV["SMTP_TEST_FROM_ENV"] == "hash"
      settings = {"CUSTOM_HOST" => ENV["SMTP_TEST_HOST"], "CUSTOM_PORT" => ENV["SMTP_TEST_PORT"],
                  "CUSTOM_MODE" => ENV["SMTP_TEST_MODE"], "CUSTOM_CA_FILE" => ENV["SMTP_TEST_CA"],
                  "CUSTOM_USERNAME" => "fixture-user", "CUSTOM_PASSWORD" => "fixture-password"}
      Facet::Mail::SMTPDelivery.from_env(prefix: "CUSTOM_", env: settings)
    elsif ENV["SMTP_TEST_FROM_ENV"]
      Facet::Mail::SMTPDelivery.from_env
    else
      Facet::Mail::SMTPDelivery.new(**options)
    end
    ENV["SMTP_TEST_REJECTIONS"].to_i.times do
      begin
        delivery.deliver(message)
        raise "expected authentication rejection"
      rescue Facet::Mail::DeliveryError => error
        raise "unexpected authentication outcome: #{error.kind}/#{error.smtp_status}" unless error.kind == :permanent && error.smtp_status == 535
      end
    end
    raise "expected message" unless delivery.deliver(message).equal?(message)
  end
  STDOUT.write(message.to_eml)
rescue Facet::Mail::DeliveryError => error
  raise "delivery error exposed its cause" unless error.cause.nil?
  puts [error.kind, error.smtp_status].join("/")
  puts error.message
  exit 1
end
