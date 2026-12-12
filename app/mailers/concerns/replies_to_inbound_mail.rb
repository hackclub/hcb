# frozen_string_literal: true

# For mailers that answer an email someone sent to one of our mailboxes. Pass
# the ActionMailbox::InboundEmail as `mail:`; the reply goes back to its
# sender (unless `to:` is given) and threads under it.
module RepliesToInboundMail
  extend ActiveSupport::Concern

  included do
    before_action { @inbound_mail = params[:mail] }
    before_action { @reply_to = params[:reply_to] }
    before_action { @to = params[:to] || @inbound_mail&.mail&.from&.first }

    default to: -> { @to },
            reply_to: -> { @reply_to },
            subject: -> { @inbound_mail&.mail&.subject },
            in_reply_to: -> { @inbound_mail&.message_id },
            references: -> { [@inbound_mail&.mail&.header&.[]("References")&.value, @inbound_mail&.message_id].compact.join(" ") }
  end
end
