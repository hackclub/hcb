# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::PaymentsController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance, organizers: [user]) }

  let(:ach_details) { { type: "ach_transfer", account_number: "123456789", routing_number: "021000021" } }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
    stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { full_name: "Chase" })
    request.accept = "application/json" # the routes' default, which controller specs skip
    authenticate
  end

  def authenticate(as: user, scopes: "read write")
    request.headers["Authorization"] = "Bearer #{create(:api_token, user: as, scopes:).plaintext_token}"
  end

  # A corporation needs no tax form for general services, so a payment to one
  # goes out as soon as it has a payout method.
  def managed_payee(payout_method: false, **attributes)
    legal_entity = create(:legal_entity, entity_type: :corporation, managing_event: event, name: "Hack Supplies Inc.")
    create(:legal_entity_payout_method_ach, legal_entity:, default: true) if payout_method
    create(:payee, event:, legal_entity:, **attributes)
  end

  def payment_with_failed_transfer(payee, **attributes)
    allow_any_instance_of(AchTransfer).to receive(:save!).and_raise("Column is down")
    payment = create(:payment, payee:, **attributes)
    allow_any_instance_of(AchTransfer).to receive(:save!).and_call_original
    expect(payment.attempts.reload.sole).to be_failed
    payment
  end

  def receipt = fixture_file_upload("receipt.png", "image/png")

  def create_payment(payee, **attributes)
    post(:create, params: {
           organization_id: event.public_id,
           payment: { payee_id: payee.public_id, amount_cents: 100_00, purpose: "Snacks", file: receipt, **attributes }
         })
  end

  describe "#index" do
    it "lists the organization's payments, newest first, a page at a time" do
      older, newer = Array.new(2) { create(:payment, payee: create(:payee, event:)) }
      create(:payment)

      get(:index, params: { organization_id: event.public_id, limit: 1 })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 2, "has_more" => true)
      expect(response.parsed_body["data"].pluck("id")).to eq([newer.public_id])

      get(:index, params: { organization_id: event.public_id, limit: 1, after: newer.public_id })

      expect(response.parsed_body).to include("total_count" => 2, "has_more" => false)
      expect(response.parsed_body["data"].pluck("id")).to eq([older.public_id])
    end

    it "refuses a cursor from another organization" do
      get(:index, params: { organization_id: event.public_id, after: create(:payment).public_id })

      expect(response).to have_http_status(:bad_request)
    end

    it "keeps paging a status from a payment that has since left it" do
      payee = create(:payee, event:)
      older, newer = Array.new(2) { create(:payment, payee:) }
      newer.update!(aasm_state: "canceled")

      get(:index, params: { organization_id: event.public_id, status: "pending_legal_entity", after: newer.public_id })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["data"].pluck("id")).to eq([older.public_id])
    end

    it "refuses a cursor that isn't a payment" do
      get(:index, params: { organization_id: event.public_id, after: "pay_nope" })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["After parameter 'pay_nope' not found"])
    end

    it "refuses an organization without Payments" do
      Flipper.disable(:payments_contractors_refresh_2026_06_26, event)

      get(:index, params: { organization_id: event.public_id })

      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a negative limit" do
      get(:index, params: { organization_id: event.public_id, limit: -2 })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Limit can't be negative. '-2' is invalid."])
    end

    it "filters by status and payee" do
      payee = create(:payee, event:)
      pending = create(:payment, payee:)
      sent = create(:payment, :sent, payee:)
      create(:payment, :rejected, payee:)
      create(:payment, payee: create(:payee, event:))

      get(:index, params: { organization_id: event.public_id, payee_id: payee.public_id, status: "pending_legal_entity,sent" })

      expect(response.parsed_body["data"].pluck("id")).to eq([sent.public_id, pending.public_id])
    end

    it "refuses an unknown status, and another organization's payee" do
      get(:index, params: { organization_id: event.public_id, status: "nope" })
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"].sole).to include("Unknown status: nope")

      get(:index, params: { organization_id: event.public_id, payee_id: create(:payee).public_id })
      expect(response).to have_http_status(:not_found)
    end

    it "takes the same number of queries for any number of payments" do
      make_payment = lambda do
        payment = create(:payment, payee: managed_payee(payout_method: true))
        payment.attempts.reload
      end
      queries = lambda do
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get(:index, params: { organization_id: event.public_id }) }
        expect(response).to have_http_status(:ok), response.body
        count
      end

      make_payment.call
      queries.call # warms per-process caches
      one = queries.call
      3.times { make_payment.call }

      expect(queries.call).to eq(one)
      expect(response.parsed_body["data"].size).to eq(4)
    end
  end

  describe "#show" do
    it "describes a payment waiting on its recipient" do
      payment = create(:payment, payee: create(:payee, event:, legal_entity: nil), creator: user)

      get(:show, params: { id: payment.public_id })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include(
        "id"              => payment.public_id,
        "object"          => "payment",
        "status"          => "pending_legal_entity",
        "status_text"     => "Awaiting recipient",
        "amount_cents"    => 100_00,
        "currency"        => "USD",
        "classification"  => "general_services",
        "cancelable"      => true,
        "retryable"       => false,
        "payout_method"   => nil,
        "latest_attempt"  => nil,
        "organization_id" => event.public_id,
        "payee_id"        => payment.payee.public_id,
        "creator_id"      => user.public_id
      )
    end

    it "expands the organization, payee and creator" do
      payment = create(:payment, payee: create(:payee, event:, display_name: "Orpheus"), creator: user)

      get(:show, params: { id: payment.public_id, expand: "organization,payee,creator" })

      expect(response.parsed_body).to include(
        "organization" => a_hash_including("id" => event.public_id),
        "payee"        => a_hash_including("id" => payment.payee.public_id, "name" => "Orpheus"),
        "creator"      => a_hash_including("id" => user.public_id)
      )
    end

    it "shows a failed transfer on a sent payment as retryable" do
      payment = payment_with_failed_transfer(managed_payee(payout_method: true))
      payment.update_columns(aasm_state: "sent")

      get(:show, params: { id: payment.public_id })

      expect(response.parsed_body).to include("status" => "sent", "retryable" => true)
      expect(response.parsed_body["latest_attempt"]).to include("status" => "failed", "transaction_id" => nil)
    end

    context "when the recipient entered their own payout details" do
      let_it_be(:sub_event) { create(:event, parent: event) }

      def payment_to_own_details
        payee = create(:payee, event: sub_event)
        create(:legal_entity_payout_method_ach, legal_entity: payee.legal_entity, default: true)
        create(:payment, payee:)
      end

      before { Flipper.enable(:payments_contractors_refresh_2026_06_26, sub_event) }

      it "shows them to the organization's own team" do
        create(:organizer_position, user:, event: sub_event)

        get(:show, params: { id: payment_to_own_details.public_id })

        expect(response.parsed_body["payout_method"]).to match("type" => "ach_transfer", "summary" => be_present)
      end

      it "shows a parent organization's team the type, and no more" do
        payment = payment_to_own_details

        get(:show, params: { id: payment.public_id })
        expect(response).to have_http_status(:ok), response.body
        expect(response.parsed_body["payout_method"]).to eq("type" => "ach_transfer", "summary" => nil)

        get(:index, params: { organization_id: sub_event.public_id })
        expect(response.parsed_body["data"].sole["payout_method"]).to eq("type" => "ach_transfer", "summary" => nil)
      end

      it "shows them to staff" do
        payment = payment_to_own_details

        { "read admin:read" => create(:user, :make_auditor), "read write admin:write" => create(:user, :make_admin) }.each do |scopes, as|
          authenticate(as:, scopes:)

          get(:show, params: { id: payment.public_id })

          expect(response.parsed_body["payout_method"]).to match("type" => "ach_transfer", "summary" => be_present)
        end
      end

      it "shows a parent organization's team the details their organization entered" do
        legal_entity = create(:legal_entity, entity_type: :corporation, managing_event: sub_event)
        create(:legal_entity_payout_method_ach, legal_entity:, default: true)
        payment = create(:payment, payee: create(:payee, event: sub_event, legal_entity:))

        get(:show, params: { id: payment.public_id })

        expect(response.parsed_body["payout_method"]).to match("type" => "ach_transfer", "summary" => be_present)
      end
    end

    it "keeps working for staff once the organization is deleted" do
      payment = create(:payment, payee: create(:payee, event: create(:event)))
      payment.event.destroy!
      authenticate(as: create(:user, :make_auditor), scopes: "read admin:read")

      get(:show, params: { id: payment.public_id, expand: "payee" })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("organization_id" => nil)
    end
  end

  describe "#create" do
    it "holds a payment until its recipient has onboarded" do
      payee = create(:payee, event:, legal_entity: nil)

      create_payment(payee, classification: "goods")

      expect(response).to have_http_status(:created), response.body
      payment = payee.payments.sole
      expect(payment).to have_attributes(creator: user, amount_cents: 100_00, purpose: "Snacks", classification: "goods", currency: "USD")
      expect(payment.receipts.sole).to have_attributes(user:, upload_method: "api")
      expect(response.parsed_body).to include("id" => payment.public_id, "status" => "pending_legal_entity")
      expect(PaymentMailer).to have_received(:with).with(payment:)
    end

    it "saves the payout details of a managed payee and starts the transfer" do
      payee = managed_payee

      expect { create_payment(payee, payout_method: ach_details) }.to change(event.ach_transfers, :count).by(1)

      expect(response).to have_http_status(:created), response.body
      expect(payee.legal_entity.reload.default_payout_method.details).to have_attributes(account_number: "123456789", routing_number: "021000021")

      transfer = event.ach_transfers.last
      expect(transfer).to have_attributes(amount: 100_00, account_number: "123456789", creator: user)
      expect(response.parsed_body).to include(
        "status"         => "under_review",
        "payout_method"  => { "type" => "ach_transfer", "summary" => "Account ••••6789" },
        "latest_attempt" => a_hash_including("status" => "under_review", "transaction_id" => transfer.local_hcb_code.public_id)
      )
      expect(response.body).not_to include("123456789")
    end

    it "uses the payout details already saved on a managed payee" do
      payee = managed_payee(payout_method: true)

      expect { create_payment(payee) }.not_to change(LegalEntity::PayoutMethod, :count)

      expect(response).to have_http_status(:created), response.body
      expect(response.parsed_body).to include("status" => "under_review")
    end

    {
      "check"              => [{ address_line1: "1 Main St", address_city: "Shelburne", address_state: "VT", address_postal_code: "05482" }, LegalEntity::PayoutMethod::Check],
      "international_wire" => [{ address_line1: "1 Main St", address_city: "Ottawa", address_state: "Ontario", address_postal_code: "K1A 0A6", recipient_country: "CA", recipient_name: "Orpheus", bic_code: "NOSCCATT", account_number: "123456789" }, LegalEntity::PayoutMethod::Wire],
    }.each do |type, (details, details_class)|
      it "accepts #{type} details" do
        stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "CA" })
        payee = managed_payee

        create_payment(payee, payout_method: { type:, **details })

        expect(response).to have_http_status(:created), response.body
        expect(payee.legal_entity.reload.default_payout_method.details).to be_a(details_class).and have_attributes(details)
        expect(response.parsed_body).to include("status" => "under_review", "payout_method" => a_hash_including("type" => type))
      end
    end

    # Each leaves no payment, receipt or payout method behind.
    describe "refusals" do
      def expect_refusal(message, status: :bad_request, &)
        expect(&).to change(Payment, :count).by(0).and change(Receipt, :count).by(0).and change(LegalEntity::PayoutMethod, :count).by(0)
        expect(response).to have_http_status(status), response.body
        expect(response.parsed_body["messages"]).to include(a_string_including(message))
      end

      it "needs a file" do
        expect_refusal("Please attach a receipt or invoice") { create_payment(create(:payee, event:), file: nil) }
      end

      it "doesn't take a stored file's signed ID as the file" do
        blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("x"), filename: "x.png")

        expect_refusal("Please attach a receipt or invoice") { create_payment(create(:payee, event:), file: blob.signed_id) }
      end

      it "needs a payout method for a managed payee without one" do
        expect_refusal("Please choose a payout method") { create_payment(managed_payee) }
      end

      it "refuses an unknown payout method type" do
        expect_refusal("must be one of: ach_transfer, check, international_wire, wise_transfer") { create_payment(managed_payee, payout_method: { type: "cash" }) }
        expect_refusal("must be one of") { create_payment(managed_payee, payout_method: "ach_transfer") }
      end

      it "says what's wrong with the payout details" do
        expect_refusal("must be 9 digits") { create_payment(managed_payee, payout_method: { **ach_details, routing_number: "1" }) }
        expect(response.parsed_body).to eq("error" => "invalid_record", "messages" => ["Routing number must be 9 digits"])
      end

      it "says which wire or Wise field is missing" do
        stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
        wire = { type: "international_wire", address_line1: "1 Main St", address_city: "Berlin", address_state: "Berlin", address_postal_code: "10115", recipient_country: "DE", recipient_name: "Orpheus", bic_code: "DEUTDEFF", account_number: "DE89370400440532013000" }
        wise = { type: "wise_transfer", address_line1: "1 Main St", address_city: "Berlin", address_state: "Berlin", address_postal_code: "10115", recipient_country: "DE", recipient_name: "Orpheus", currency: "EUR", recipient_birthday: "01/01/1990" }

        # With or without a format to check against (Germany has one), and never both messages.
        [wire.except(:account_number), wire.merge(account_number: " "), wire.except(:account_number).merge(recipient_country: "CA", bic_code: "NOSCCATT")].each do |details|
          expect_refusal("Account number can't be blank") { create_payment(managed_payee, payout_method: details) }
          expect(response.parsed_body["messages"].grep(/Account number/)).to eq(["Account number can't be blank"])
        end
        expect_refusal("Account number does not meet the required format for this country") { create_payment(managed_payee, payout_method: wire.merge(account_number: "12345")) }
        expect_refusal("Address postal code does not meet the required format for this country") { create_payment(managed_payee, payout_method: wire.except(:address_postal_code)) }
        expect_refusal("Address postal code can't be blank") { create_payment(managed_payee, payout_method: wise.except(:address_postal_code)) }
      end

      it "refuses masked payout details, which the web form takes to mean the saved ones" do
        payee = managed_payee(payout_method: true)

        expect_refusal("Payout details can't hold masked values") { create_payment(payee, payout_method: { **ach_details, account_number: "••••6789" }) }
      end

      it "refuses payout details for a recipient who enters their own" do
        expect_refusal("enters their own payout details") { create_payment(create(:payee, event:), payout_method: ach_details) }
      end

      it "refuses more than the organization has" do
        allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(99_99)
        expect_refusal("doesn't have enough money to send this payment! Your balance is $99.99.") { create_payment(create(:payee, event:)) }
      end

      it "refuses an invalid amount, purpose or classification" do
        payee = create(:payee, event:)

        expect_refusal("must be greater than 0") { create_payment(payee, amount_cents: -1) }
        expect_refusal("Amount") { create_payment(payee, amount_cents: nil) }
        expect_refusal("Purpose can't be blank") { create_payment(payee, purpose: "") }
        expect_refusal("is not a valid classification") { create_payment(payee, classification: "bribe") }
      end

      it "takes a blank classification as the default one" do
        create_payment(create(:payee, event:), classification: "")

        expect(response).to have_http_status(:created), response.body
        expect(Payment.sole).to have_attributes(classification: "general_services")
      end

      it "refuses an amount that isn't a whole number of cents" do
        payee = create(:payee, event:)

        ["12.50", "1e3", "12 dollars"].each do |amount_cents|
          expect_refusal("The amount must be a whole number of cents.") { create_payment(payee, amount_cents:) }
        end
      end

      it "refuses a payment that isn't an object, or has none of its fields" do
        ["Snacks", { file: receipt }].each do |payment|
          expect_refusal("param is missing or the value is empty or invalid: payment") { post(:create, params: { organization_id: event.public_id, payment: }) }
          expect(response.parsed_body["error"]).to eq("invalid_operation")
        end
      end

      it "stops at the sudo mode threshold" do
        payee = create(:payee, event:)

        expect_refusal("above the sudo mode threshold of $500.00 are not allowed via API") { create_payment(payee, amount_cents: 500_01) }

        create_payment(payee, amount_cents: 500_00)
        expect(response).to have_http_status(:created), response.body
      end

      it "won't redirect a waiting payment above the threshold to new payout details" do
        payee = managed_payee(payout_method: true)
        payment_with_failed_transfer(payee, amount_cents: 600_00)

        expect_refusal("payout details can't be changed via API") { create_payment(payee, payout_method: ach_details) }
      end

      it "counts waiting payments to every payee of the same legal entity" do
        payee = managed_payee(payout_method: true)
        # Older managed entities can have a second payee, which is no longer allowed.
        twin = build(:payee, event:, legal_entity: payee.legal_entity, archived_at: Time.current).tap { |record| record.save!(validate: false) }
        payment_with_failed_transfer(twin, amount_cents: 600_00)

        expect_refusal("payout details can't be changed via API") { create_payment(payee, payout_method: ach_details) }
      end

      it "can't find another organization's payee, or an archived one" do
        [create(:payee), create(:payee, event:, archived_at: Time.current)].each do |payee|
          expect_refusal("Couldn't locate that Payee", status: :not_found) { create_payment(payee) }
        end
      end
    end

    it "refuses a member, a frozen organization and one without Payments" do
      payee = create(:payee, event:)

      authenticate(as: create(:organizer_position, event:, role: :member).user)
      create_payment(payee)
      expect(response).to have_http_status(:forbidden)

      authenticate
      event.update!(financially_frozen: true)
      create_payment(payee)
      expect(response).to have_http_status(:forbidden)

      event.update!(financially_frozen: false)
      Flipper.disable(:payments_contractors_refresh_2026_06_26, event)
      create_payment(payee)
      expect(response).to have_http_status(:forbidden)

      expect(Payment.count).to eq(0)
    end
  end

  describe "#cancel" do
    it "cancels the payment and its transfer" do
      create_payment(managed_payee, payout_method: ach_details)
      payment = Payment.sole

      post(:cancel, params: { id: payment.public_id })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("status" => "canceled", "cancelable" => false)
      expect(payment.reload).to be_canceled
      expect(event.ach_transfers.last).to be_rejected
    end

    it "refuses a payment that's done" do
      payment = create(:payment, :successful, payee: create(:payee, event:))

      post(:cancel, params: { id: payment.public_id })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("error" => "invalid_operation", "messages" => ["This payment can't be canceled."])
      expect(payment.reload).to be_successful
    end

    it "refuses everyone once the organization is deleted" do
      payment = create(:payment, payee: create(:payee, event:))
      payment.event.destroy!

      [[user, "read write"], [create(:user, :make_admin), "read write admin:read admin:write"]].each do |as, scopes|
        authenticate(as:, scopes:)

        %i[cancel retry].each do |action|
          post(action, params: { id: payment.public_id })
          expect(response).to have_http_status(:forbidden)
        end
      end
      expect(payment.reload).to be_pending_legal_entity
    end
  end

  describe "#retry" do
    let(:payee) { managed_payee(payout_method: true) }

    it "starts another transfer" do
      payment = payment_with_failed_transfer(payee)

      expect { post(:retry, params: { id: payment.public_id }) }.to change(event.ach_transfers, :count).by(1)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("status" => "under_review", "retryable" => false)
    end

    it "refuses a payment with no failed transfer to retry" do
      waiting = create(:payment, payee: create(:payee, event:, legal_entity: nil))
      in_review = create(:payment, payee:)
      expect(in_review.attempts.reload.sole).to be_under_review

      [waiting, in_review].each do |payment|
        expect { post(:retry, params: { id: payment.public_id }) }.not_to change(Payment::Attempt, :count)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["This payment can't be retried."])
      end
    end

    it "refuses a recipient who can no longer be paid" do
      payment = payment_with_failed_transfer(payee)
      payment.update!(classification: :attorney_or_medical_services) # now needs a tax form the recipient hasn't given

      expect { post(:retry, params: { id: payment.public_id }) }.to change(Payment::Attempt, :count).by(0).and change(event.ach_transfers, :count).by(0)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Legal entity must be payable"])
    end

    it "stops at the sudo mode threshold" do
      payment = payment_with_failed_transfer(payee, amount_cents: 500_01)

      expect { post(:retry, params: { id: payment.public_id }) }.not_to change(Payment::Attempt, :count)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Payments above the sudo mode threshold of $500.00 are not allowed via API."])
    end

    it "refuses a frozen organization" do
      payment = payment_with_failed_transfer(payee)
      event.update!(financially_frozen: true)

      post(:retry, params: { id: payment.public_id })

      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a member" do
      payment = payment_with_failed_transfer(payee)
      authenticate(as: create(:organizer_position, event:, role: :member).user)

      expect { post(:retry, params: { id: payment.public_id }) }.not_to change(Payment::Attempt, :count)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "restricted tokens" do
    let(:payment) { create(:payment, payee: create(:payee, event:)) }

    it "reads with payments:read only" do
      authenticate(scopes: "restricted payments:read")

      get(:show, params: { id: payment.public_id })
      expect(response).to have_http_status(:ok)
      get(:index, params: { organization_id: event.public_id })
      expect(response).to have_http_status(:ok)
      post(:cancel, params: { id: payment.public_id })
      expect(response).to have_http_status(:forbidden)
      post(:retry, params: { id: payment.public_id })
      expect(response).to have_http_status(:forbidden)
      expect { create_payment(payment.payee) }.not_to change(Payment, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "writes with payments:write only" do
      authenticate(scopes: "restricted payments:write")

      get(:show, params: { id: payment.public_id })
      expect(response).to have_http_status(:forbidden)
      post(:cancel, params: { id: payment.public_id })
      expect(response).to have_http_status(:ok)
    end
  end
end
