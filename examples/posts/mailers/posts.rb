require "facet/mail"

class PostsMailer
  def initialize(from:, delivery:)
    @from = from
    @delivery = delivery
  end

  def deliver(to:, subject:, text:, html: nil, message_id: nil)
    @delivery.deliver(Facet::Mail::Message.new(
      from: @from, to: to, subject: subject, text: text, html: html, message_id: message_id
    ))
  end
end
