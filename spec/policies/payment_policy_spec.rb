# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentPolicy, type: :policy do
  let(:user) { create(:user) }
  let(:event) { create(:event, organizers: [user]) }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
  end

  describe "for the org" do
    subject { described_class.new(event, user:) }

    it "lets a manager start a payment" do
      expect(subject.apply(:new?)).to be(true)
      expect(subject.apply(:create?)).to be(true)
    end

    it "refuses a frozen org" do
      event.update!(financially_frozen: true)

      expect(subject.apply(:new?)).to be(false)
      expect(subject.apply(:create?)).to be(false)
    end
  end

  describe "for a payment" do
    let(:payment) { create(:payment, payee: create(:payee, event:)) }

    subject { described_class.new(payment, user:) }

    before do
      allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
    end

    it "lets a manager cancel and retry" do
      expect(subject.apply(:cancel?)).to be(true)
      expect(subject.apply(:retry?)).to be(true)
    end

    it "still lets a frozen org cancel, but not retry" do
      payment.event.update!(financially_frozen: true)

      expect(subject.apply(:cancel?)).to be(true)
      expect(subject.apply(:retry?)).to be(false)
    end
  end
end
