# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransfersController, type: :controller do
  include SessionSupport

  # Approving a Wise transfer only assigns it to the admin; they send it next
  # from the review page, so approving from a table's popover must not go back
  # to the table.
  it "goes to the review page after approving, even from a table" do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)

    allow_any_instance_of(WiseTransfer).to receive(:generate_quote!)
    transfer = WiseTransfer.new(
      event: create(:event, :with_positive_balance), user: create(:user), amount_cents: 5_500, currency: "USD", quoted_usd_amount_cents: 5_500,
      recipient_name: "Orpheus", recipient_email: "payee@example.com", payment_for: "Venue deposit", recipient_country: "US",
      address_line1: "24 New Hampshire", address_city: "Irvine", address_state: "CA", address_postal_code: "92602"
    )
    transfer.run_callbacks(:validation) { true }
    transfer.save!(validate: false)

    allow_any_instance_of(described_class).to receive(:enforce_sudo_mode).and_return(true)
    allow_any_instance_of(described_class).to receive(:ensure_admin_may_approve!)
    allow_any_instance_of(described_class).to receive(:ensure_legal_entity_payable!)
    allow_any_instance_of(WiseTransfer).to receive(:mark_approved!)
    request.env["HTTP_REFERER"] = "http://test.host#{wise_transfers_admin_index_path}"

    post :approve, params: { id: transfer.id }

    expect(response).to redirect_to(wise_transfer_process_admin_path(transfer))
    expect(flash[:success]).to eq("You have assigned yourself to this Wise transfer.")
  end
end
