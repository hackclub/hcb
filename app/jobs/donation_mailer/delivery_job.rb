# frozen_string_literal: true

class DonationMailer
  class DeliveryJob < MailDeliveryJob
    # A donor receipt whose PDF couldn't be rendered is tried again rather than sent without it.
    # After the last try it's sent the ordinary way, which gives the PDF one more go and then
    # falls back to the email on its own, so the donor is never left without a receipt.
    retry_on ReceiptPdfUnavailable, wait: 30.seconds, attempts: 3 do |job, _error|
      DonationMailer.with(donation: job.arguments.last[:params][:donation]).donor_receipt.deliver_later
    end

  end

end
