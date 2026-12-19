# frozen_string_literal: true

class ChargeDisputeMailerPreview < ActionMailer::Preview
  def opened
    ChargeDisputeMailer.with(charge_dispute: ChargeDispute.last).opened
  end

  def deadline_approaching
    ChargeDisputeMailer.with(charge_dispute: ChargeDispute.needs_response.last || ChargeDispute.last).deadline_approaching
  end

  def status_changed
    ChargeDisputeMailer.with(charge_dispute: ChargeDispute.where.not(status: :needs_response).last).status_changed
  end

end
