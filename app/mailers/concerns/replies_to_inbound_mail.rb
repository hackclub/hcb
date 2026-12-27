# frozen_string_literal: true

# For mailers that answer an email someone sent to one of our mailboxes. Pass
# the ActionMailbox::InboundEmail as `mail:`; the reply goes back to its
# sender (unless `to:` is given) and threads under it.
#
# Anyone can put any address in From, so the reply may go to someone who never
# emailed us. Don't copy the inbound email's text (its subject, for one) into it.
module RepliesToInboundMail
  extend ActiveSupport::Concern

  # Domains our mailboxes receive email at.
  REPLY_TO_DOMAINS = %w[hackclub.com hcb.hackclub.com hcb.gg].freeze

  included do
    before_action { @inbound_mail = params[:mail] }
    # Mailboxes pass the address the email was sent to, which its To header can
    # make anything. Replies must only ever come back to us.
    before_action { @reply_to = params[:reply_to] if params[:reply_to]&.downcase&.end_with?(*REPLY_TO_DOMAINS.map { |domain| "@#{domain}" }) }
    before_action { @to = params[:to] || @inbound_mail&.mail&.from&.first }

    default to: -> { @to },
            reply_to: -> { @reply_to },
            in_reply_to: -> { @inbound_mail&.message_id },
            references: -> { @inbound_mail&.message_id }
  end
end
