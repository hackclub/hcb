# frozen_string_literal: true

require "rails_helper"

# Orgs with Payments send payments instead of ACH transfers, checks, wires and
# Wise transfers, so there only admins may still create those directly.
RSpec.describe "Manual transfers on an org with Payments", type: :request do
  let_it_be(:manager) { create(:user) }
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:event) { create(:event, :with_positive_balance, organizers: [manager]) }

  before { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) }

  forms = {
    ach_transfer: ->(event) { [new_event_ach_transfer_path(event), event_ach_transfers_path(event)] },
    increase_check: ->(event) { [new_event_increase_check_path(event), event_increase_checks_path(event)] },
    wire: ->(event) { [new_event_wire_path(event), event_wires_path(event)] },
    wise_transfer: ->(event) { [new_event_wise_transfer_path(event), event_wise_transfers_path(event)] },
  }

  def unauthorized_flash = AuthorizationMatrix::NOT_AUTHORIZED_FLASH

  context "as a manager" do
    before { authz_sign_in(manager) }

    forms.each do |type, paths|
      it "refuses the #{type} form and submitting it" do
        new_path, create_path = instance_exec(event, &paths)

        get new_path
        expect(flash[:error]).to eq(unauthorized_flash)

        expect { post create_path, params: { type => { amount: "10", recipient_name: "Orpheus" } } }
          .not_to(change { event.public_send(type.to_s.pluralize).count })
        expect(flash[:error]).to eq(unauthorized_flash)
      end
    end

    it "hides the manual transfer button on the payment form, but keeps HCB transfers" do
      get new_event_payment_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Send transfer manually")
      expect(response.body).to include("Welcome to the new payments form!")
      expect(response.body).not_to include(new_event_ach_transfer_path(event))
      expect(response.body).to include(new_disbursement_path(source_event_id: event.slug))
    end

    it "sends the transfer type picker to payments" do
      get event_transfers_new_path(event)

      expect(response).to redirect_to(event_payments_path(event))
    end

    it "still opens the HCB transfer form" do
      get new_disbursement_path(source_event_id: event.slug)

      expect(response).to have_http_status(:ok)
    end
  end

  context "as an admin" do
    before { authz_sign_in(admin) }

    forms.each do |type, paths|
      it "opens the #{type} form" do
        get instance_exec(event, &paths).first

        expect(response).to have_http_status(:ok)
      end
    end

    it "shows the manual transfer button on the payment form" do
      get new_event_payment_path(event)

      expect(response.body).to include("Send transfer manually")
    end
  end

  describe "v4" do
    %i[ach_transfer check wire].each do |type|
      it "refuses a manager creating the #{type}" do
        post "/api/v4/#{type.to_s.pluralize}", params: { event_id: event.public_id, type => { recipient_name: "Orpheus" } }, headers: authz_v4_headers(manager)

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body["error"]).to eq("not_authorized")
      end
    end
  end

  it "links the failure email to a new payment" do
    transfer = create(:ach_transfer, event:, creator: manager)
    transfer.reload_ledger_item
    email = AchTransferMailer.with(ach_transfer: transfer, reason: "Account closed").notify_failed

    expect(email.body.encoded).to include(new_event_payment_path(event))
  end
end
