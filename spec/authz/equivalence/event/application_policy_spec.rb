# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::ApplicationPolicy, type: :policy do
  authz_equivalence do |_event, user|
    application = lambda do |applicant, state = "draft", cosigner_pending: nil|
      Event::Application.new(user: applicant, aasm_state: state).tap do |app|
        next if cosigner_pending.nil?

        allow(app).to receive(:contract).and_return(double(party: double(pending?: cosigner_pending)))
      end
    end
    other = create(:user)
    records = {
      "someone else's draft"             => application.call(other),
      "someone else's submitted"         => application.call(other, "submitted"),
      "someone else's, cosigner pending" => application.call(other, "submitted", cosigner_pending: true),
    }
    if user
      records["the persona's draft"] = application.call(user)
      records["the persona's submitted"] = application.call(user, "submitted")
      records["the persona's, cosigner pending"] = application.call(user, "submitted", cosigner_pending: true)
      records["the persona's, cosigner signed"] = application.call(user, "submitted", cosigner_pending: false)
    end
    records
  end
end
