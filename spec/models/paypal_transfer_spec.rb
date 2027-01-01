# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaypalTransfer do
  describe "state timestamps" do
    let_it_be(:event) { create(:event) }
    let(:paypal_transfer) { create(:paypal_transfer, event:) }

    before { freeze_time }

    # Saves past validation, as the factory does
    def move_to(event_name)
      paypal_transfer.public_send(event_name)
      paypal_transfer.save!(validate: false)
    end

    it "records the deposit" do
      move_to(:mark_approved)
      move_to(:mark_deposited)

      expect(paypal_transfer.reload).to have_attributes(approved_at: Time.current, deposited_at: Time.current)
    end

    it "records a rejection" do
      move_to(:mark_rejected)

      expect(paypal_transfer.reload).to have_attributes(rejected_at: Time.current, canceled_at: nil, failed_at: nil)
    end

    it "records a failure" do
      move_to(:mark_failed)

      expect(paypal_transfer.reload).to have_attributes(failed_at: Time.current, rejected_at: nil)
    end
  end
end
