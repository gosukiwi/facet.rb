# Mail

An application operation builds a message and passes it to an injected delivery
adapter. Require `facet/mail` to use messages, capture mail in tests, or write
local previews. Require `facet/mail/smtp` to send through an SMTP relay.

## Configure from the environment

Facet configures `services.mailer` when it builds the services for an HTTP
handler slot or a background worker. Set `FACET_MAIL_MODE=preview` for file
previews or `FACET_MAIL_MODE=smtp` for relay delivery. An unset mode or `off`
gives operations a nil mailer. To override the default, pass a zero-argument
`mailer:` callable to `Facet::Application.new`.

Require `facet/mail/configuration` when using the factory outside the
application's services:

```ruby
require "facet/mail/configuration"
mailer = Facet::Mail.from_env
```

The factory validates the mode when it builds the mailer. It reads `FACET_MAIL_FROM` and, for
preview, `FACET_MAIL_PREVIEW_DIR` when the first message is delivered. SMTP
uses `SMTP_` settings described below. Pass `prefix:` and `smtp_prefix:` to
change the key prefixes, and `environment:` to supply a `Facet::Environment`
backed by a different hash-like source. A disabled factory returns nil. The
resulting mailer caches its adapter after its first successful configuration.

## Use a configured mailer

A `Facet::Mail::Mailer` binds a sender to a delivery adapter. Inject it into
operations that compose mail, and call `deliver` with the message details:

```ruby
mailer = Facet::Mail::Mailer.new(from: "hello@example.org", delivery: delivery)
mailer.deliver(to: "reader@example.org", subject: "Welcome", text: "Welcome!")
```

`deliver` also accepts `html:` and `message_id:` and returns the adapter's
result. You can instead build and deliver a `Message` directly.

## Build a message

Create a `Facet::Mail::Message` with `from:`, `to:`, `subject:`, and `text:`.
Pass `html:` for an optional HTML alternative. The sender is one bare ASCII
email address, and recipients can be a single address or a nonempty array of
addresses. The subject and both body parts use UTF-8. Supply a plain-text body
even when you include HTML.

Use `Facet::Mail::Message.valid_address?(value)` at an input boundary to check
whether Facet accepts a single address as a sender or recipient. It applies
the same syntax checks as message construction.

The message exposes `from`, `to` (an array), `subject`, `text`, `html`, and
`message_id`. Use `to_eml` to get the MIME message, including its headers and
encoded body parts. Facet generates a Message-ID unless you provide one with
`message_id:`. Supply a value in the form `<welcome.123@example.org>`, with a
dot-atom local part and a DNS name. An ID persisted with a job can correlate
attempts when the operation constructs a new message on retry.

## Render HTML in an operation

Place an RBX template in the app's `mailers/` directory. Facet compiles these
files recursively for the native server and for operation tests. Call a named
module's `render` method with ordinary Ruby arguments and pass the fragment's
`markup` to the message. RBX escapes interpolated HTML text and attributes.
Templates can import other server RBX files with literal `require_relative`
paths. Mail views support inline styles and plain HTML. The compiler rejects
`.client.rbx` imports, CSS module imports, and `JavaScriptImportMap` throughout
the mail view graph. Literal script tags in a mail template fail the build.
In shared components, script tags fail only when rendered in mail. During a
mail render, Facet also rejects a tag that
resolves to a browser component loaded by a web view. A shared server RBX
component can render a browser component when called from a web view.

In `mailers/welcome.rbx`:

```ruby
import_css "./welcome.mail.css", as: WelcomeStyles

module WelcomeMail
  def self.render(name)
    <p style={WelcomeStyles.heading}>Welcome, {name}!</p>
  end
end
```

In `mailers/welcome.mail.css`:

```css
.heading { font-family: sans-serif; color: #334155; }
```

A `.mail.css` file exports the declarations from each simple class selector as
a string. Use Ruby method names for the class names and place one declaration
block per name. Grouped and complex selectors, duplicate names, nested rules,
and at-rules such as `@media` are rejected with a source location. Facet inserts
the string into the `style` attribute with normal RBX escaping and does not
emit a stylesheet asset. The same import also works in a shared server component
rendered by both web pages and mail. Literal `<style>` elements remain available.
Apply each export explicitly to a `style` attribute.

In `operations/send_welcome.rb`:

```ruby
require "facet/mail"

class SendWelcome
  def initialize(delivery)
    @delivery = delivery
  end

  def call(address, name)
    message = Facet::Mail::Message.new(
      from: "hello@example.org",
      to: address,
      subject: "Welcome",
      text: "Welcome, #{name}!",
      html: WelcomeMail.render(name).markup
    )
    @delivery.deliver(message)
  end
end
```

You can also create a message and call `delivery.deliver(message)` directly for
plain-text mail.

## Preview locally

From the app directory, create a directory for previews.

```sh
mkdir -m 700 -p tmp/mail
```

In the app's local Ruby wiring, inject `FileDelivery` into the same operation
and invoke it through the usual app flow. To exercise it directly from within
the app, use:

```ruby
delivery = Facet::Mail::FileDelivery.new("tmp/mail")
path = SendWelcome.new(delivery).call("reader@example.org", "Ada")
puts path
```

`FileDelivery` takes an existing directory and writes a separate `0600` file
for each delivery. Open the returned absolute `.eml` path in a mail client.

## Test the operation

Inject a fresh `MemoryDelivery` in each test. Its `deliver` method returns the
captured message and appends it to `messages`.

```ruby
# test/operations/send_welcome_test.rb
require_relative "../../operations/send_welcome"

test "captures the welcome email" do
  delivery = Facet::Mail::MemoryDelivery.new
  SendWelcome.new(delivery).call("reader@example.org", "<Ada>")

  assert_equal 1, delivery.messages.length
  message = delivery.messages.first
  assert_equal ["reader@example.org"], message.to
  assert_equal "Welcome, <Ada>!", message.text
  assert_includes message.html, "Welcome, &lt;Ada&gt;!"
end
```

Run `facet test test/operations/send_welcome_test.rb` from the app directory.

## Deliver over SMTP

Load the SMTP adapter in the app code that configures delivery. Give it your
relay's hostname and, if the relay requires authentication, both credentials.

```ruby
require "facet/mail/smtp"

delivery = Facet::Mail::SMTPDelivery.new(
  host: ENV.fetch("SMTP_HOST"),
  username: ENV.fetch("SMTP_USERNAME"),
  password: ENV.fetch("SMTP_PASSWORD")
)
SendWelcome.new(delivery).call("reader@example.org", "Ada")
```

Alternatively, `Facet::Mail::SMTPDelivery.from_env` reads `SMTP_HOST`,
`SMTP_PORT`, `SMTP_MODE`, `SMTP_USERNAME`, `SMTP_PASSWORD`, and `SMTP_CA_FILE`.
Pass `prefix: "APP_SMTP_"` to use that prefix instead, or `env: settings` to
read from another hash-like source instead of `ENV`. Port is parsed as an
integer and mode as a symbol; the same constructor validation applies. Other
options use their constructor defaults.

The adapter accepts these options in addition to the required `host:`.

| Option | Behavior |
| --- | --- |
| `mode:` | `:starttls` requires a TLS upgrade and defaults to port 587. `:implicit_tls` starts with TLS and defaults to port 465. `:plain` defaults to port 25 and requires a literal `127.0.0.1` or `::1` address with no credentials or CA file. Plain mode is available when `FACET_ENV` is unset, `development`, or `test`. |
| `port:` | Overrides the default for the selected mode. |
| `username:`, `password:` | Supply both together to authenticate over TLS. |
| `auth:` | Defaults to `:plain`. Use `:login` if your relay requires it. |
| `ca_file:` | Takes a PEM bundle for a private CA. TLS verifies the hostname and certificate using the system trust store by default. |
| `open_timeout:`, `read_timeout:` | Set timeouts in seconds. Defaults are 10 and 30, respectively. |

`SMTPDelivery#deliver` returns the message when the relay accepts it. A final
`250` confirms acceptance even if sending `QUIT` fails.

On failure the adapter raises `Facet::Mail::DeliveryError`. Inspect `kind`
for `:temporary`, `:permanent`, or `:uncertain`. The `smtp_status` reader
provides a numeric relay status when one is available.

If the app uses a job queue, handle the error in its existing retry policy.
Retry temporary failures with bounded attempts and backoff, and surface
permanent failures for investigation. If the connection is lost after
`DATA`, the relay may already have accepted the message. Retrying an
uncertain delivery can send a duplicate. A stable Message-ID lets you
correlate attempts and provides no delivery or deduplication guarantee.
