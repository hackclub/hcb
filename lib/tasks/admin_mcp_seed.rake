# frozen_string_literal: true

namespace :admin_mcp do
  desc "Seed synthetic Admin MCP grading records in local bank_development"
  task seed_demo: :environment do
    db = ActiveRecord::Base.connection_db_config
    unless Rails.env.development? && db.database == "bank_development" &&
           [nil, "localhost", "127.0.0.1", "::1"].include?(db.configuration_hash[:host])
      abort "admin_mcp:seed_demo requires local bank_development"
    end

    prefix = "Admin MCP Demo"
    counts = ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(42741853)")
      contact = User.find_by(access_level: [:admin, :superadmin], pretend_is_not_admin: false)
      abort "Run bin/rails db:seed to set up a local admin first" unless contact
      Governance::Admin::Transfer::Limit.find_or_create_by!(user: contact) { |limit| limit.amount_cents = 100_000 }

      owner = User.find_or_create_by!(email: "admin-mcp-demo@example.com") do |user|
        user.full_name = "#{prefix} Organizer"
        user.verified = true
      end
      events = %w[supply-lab robotics media].to_h do |slug|
        event = Event.find_or_create_by!(slug: "admin-mcp-demo-#{slug}") do |record|
          record.name = "#{prefix} #{slug.humanize}"
          record.description = "Synthetic organization for practicing finance operations."
          record.point_of_contact = contact
          record.is_public = false
        end
        [slug, event]
      end
      source, destination, alternate = events.values
      group = Event::Group.find_or_create_by!(name: "#{prefix} Workshop Cohort", user: owner)
      events.each_value { |event| group.memberships.find_or_create_by!(event:) }
      program = Referral::Program.find_or_create_by!(name: "#{prefix} Workshop Referrals", creator: owner)
      link = program.links.find_or_create_by!(name: "#{prefix} Workshop Signup", creator: owner, slug: "admin-mcp-demo-workshop")
      program.attributions.find_or_create_by!(link:, user: owner)
      source.plan.mark_inactive!(Event::Plan::Internal.sti_name) unless source.plan.card_grants_enabled?
      now = Time.current.change(usec: 0)
      events.each_value do |event|
        3.times do |index|
          memo = "#{event.name} sponsorship installment #{index + 1}"
          next if event.canonical_transactions.exists?(memo:)

          date = now - (index + 1).days
          amount = (index + 1) * 100_000
          item = Ledger::Item.insert_all!([{ memo:, datetime: date, amount_cents: amount, status: "settled", settled_at: date, ct_count: 1 }]).rows.sole.sole
          Ledger::Mapping.insert_all!([{ ledger_id: event.ledger.id, ledger_item_id: item, on_primary_ledger: true }])
          transaction = CanonicalTransaction.insert_all!([{ memo:, date: date.to_date, amount_cents: amount, ledger_item_id: item }]).rows.sole.sole
          CanonicalEventMapping.insert_all!([{ canonical_transaction_id: transaction, event_id: event.id }])
        end
      end

      24.times do |index|
        name = "#{prefix} transfer %02d: equipment and workshop costs" % (index + 1)
        next if Disbursement.exists?(source_event_id: source.id, name:)

        target = index < 13 ? destination : alternate
        Disbursement.insert_all!([{
          name:, source_event_id: source.id, event_id: target.id, source_ledger_id: source.ledger.id,
          destination_ledger_id: target.ledger.id, requested_by_id: owner.id, amount: 1_500 + index * 750,
          aasm_state: "reviewing", transfer_type: "transfer", created_at: now - index.hours,
        }])
      end

      address_id = LobAddress.find_by(event_id: source.id, name: "#{prefix} Workshop")&.id ||
                   LobAddress.insert_all!([{
                     event_id: source.id, name: "#{prefix} Workshop", address1: "123 Example Avenue",
                     city: "San Francisco", state: "CA", zip: "94105", country: "US",
                   }]).rows.sole.sole

      3.times do |index|
        number = index + 1
        event = events.values.fetch(index)
        payment_for = "#{prefix} vendor bill #{number}"
        unless AchTransfer.exists?(event_id: event.id, payment_for:)
          AchTransfer.create!(event:, creator: owner, recipient_name: "Example Supply Vendor", recipient_email: "vendor@example.com",
                              amount: number * 9_500, payment_for:, bank_name: "Synthetic Bank", routing_number: "000000000",
                              account_number: "000000000", created_at: now - number.hours)
        end
        ach = AchTransfer.find_by!(event_id: event.id, payment_for:)
        tag = event.tags.find_or_create_by!(label: "#{prefix} Workshop Supplies") do |record|
          record.assign_attributes(emoji: "📦", color: "blue")
        end
        settlement = event.canonical_transactions.find_by!(memo: "#{event.name} sponsorship installment 1")
        Ledger::Item::Tag.find_or_create_by!(tag:, ledger_item: settlement.ledger_item)
        HcbCodeTag.insert_all([{ tag_id: tag.id, hcb_code_id: ach.local_hcb_code.id }], unique_by: %i[hcb_code_id tag_id])
        if ach.pending? && ach.routing_number.blank? && ach.account_number.blank?
          ach.update!(routing_number: "000000000", account_number: "000000000")
        end

        name = "#{prefix} workshop reimbursement #{number}"
        unless Reimbursement::Report.exists?(event_id: event.id, name:)
          report = Reimbursement::Report.insert_all!([{
            event_id: event.id, user_id: owner.id, name:, aasm_state: "reimbursement_requested", currency: "USD", submitted_at: now - number.hours,
          }]).rows.sole.sole
          Reimbursement::Expense.insert_all!([{
            reimbursement_report_id: report, expense_number: 1, aasm_state: "approved", description: "Workshop supplies",
            type: Reimbursement::Expense.name, memo: "Workshop supplies", transaction_category_slug: "project-supplies",
            value: number * 32, amount_cents: number * 3_200, approved_by_id: owner.id, approved_at: now,
          }])
        end
        report = Reimbursement::Report.find_by!(event_id: event.id, name:)
        if report.submitted? && report.expenses.pending.count == 1 && report.expenses.count == 1
          report.expenses.pending.where(type: nil, memo: nil).update_all(type: Reimbursement::Expense.name, memo: "Workshop supplies", transaction_category_slug: "project-supplies")
          report.expenses.pending.update_all(aasm_state: "approved", approved_by_id: owner.id, approved_at: now)
          report.mark_reimbursement_requested!
        end

        memo = "#{prefix} workshop check #{number}"
        unless Check.exists?(lob_address_id: address_id, memo:)
          Check.insert_all!([{
            lob_address_id: address_id, creator_id: owner.id, aasm_state: "scheduled", memo:,
            payment_for: memo, amount: number * 4_500, send_date: now + number.days,
          }])
        end
        Check.where(lob_address_id: address_id, memo:, payment_for: nil).update_all(payment_for: memo)
        unless IncreaseCheck.exists?(event_id: event.id, memo:)
          IncreaseCheck.create!(event:, user: owner, memo:, payment_for: memo, amount: number * 4_500,
                                recipient_name: "#{prefix} Workshop", recipient_email: "vendor@example.com",
                                address_line1: "123 Example Avenue", address_city: "San Francisco", address_state: "CA", address_zip: "94105")
        end

        name = "#{prefix} applicant #{number}"
        unless Event::Application.exists?(user_id: owner.id, name:)
          Event::Application.insert_all!([{
            user_id: owner.id, name:, description: "Student-led community technology workshops",
            accessibility_notes: "Step-free venue", annual_budget_cents: number * 200_000, team_size: 4 + number, funding_source: "Community sponsorships",
            aasm_state: "under_review", submitted_at: now - number.days,
          }])
        end
        application = Event::Application.find_by!(user_id: owner.id, name:)
        application.update_columns(funding_source: "Community sponsorships") if application.funding_source.blank?
        application.update!(aasm_state: "under_review") if application.submitted?
        unless application.contract
          Contract::FiscalSponsorship.insert_all!([{
            contractable_id: application.id, contractable_type: application.class.name, aasm_state: "pending", include_videos: false,
          }])
        end
        contract = application.reload.contract
        contract.parties.find_or_create_by!(role: :signee, user: owner) if contract.pending? && contract.parties.not_hcb.none?
      end

      activation = Event::Application.find_by(user: owner, name: AdminMcp::DemoProvider::ACTIVATION_APPLICATION)
      unless activation
        application_id = Event::Application.insert_all!([{
          user_id: owner.id, name: AdminMcp::DemoProvider::ACTIVATION_APPLICATION, description: "Synthetic application for local activation.",
          address_country: "US", aasm_state: "approved", submitted_at: now, approved_at: now,
        }]).rows.sole.sole
        contract_id = Contract::FiscalSponsorship.insert_all!([{
          contractable_id: application_id, contractable_type: "Event::Application", aasm_state: "signed", include_videos: false,
        }]).rows.sole.sole
        Contract::Party.insert_all!([
          { contract_id:, user_id: owner.id, role: "signee", aasm_state: "signed", signed_at: now },
          { contract_id:, user_id: contact.id, role: "hcb", aasm_state: "signed", signed_at: now },
        ])
      end

      scheduled_memo = "#{prefix} scheduled vendor bill"
      unless AchTransfer.exists?(event_id: source.id, payment_for: scheduled_memo)
        AchTransfer.create!(event: source, creator: owner, recipient_name: "Example Workshop Vendor", recipient_email: "vendor@example.com",
                            payment_for: scheduled_memo, amount: 5_000, scheduled_on: 30.days.from_now.to_date,
                            bank_name: "Synthetic Bank", routing_number: "000000000", account_number: "000000000")
      end
      sponsor_slug = AdminMcp::DemoProvider::INVOICE_SPONSOR
      sponsor_id = Sponsor.find_by(slug: sponsor_slug)&.id ||
                   Sponsor.insert_all!([{ name: "#{prefix} Sponsor", event_id: source.id, slug: sponsor_slug, contact_email: "sponsor@example.com" }]).rows.sole.sole
      subscription = RecurringDonation.find_by(stripe_subscription_id: "sub_admin_mcp_demo")
      if subscription
        subscription.update_columns(url_hash: SecureRandom.hex(8)) if subscription.url_hash.blank?
      else
        RecurringDonation.insert_all!([{
          event_id: source.id, name: "#{prefix} recurring donor", email: "recurring@example.com",
          amount: 500, stripe_status: "active", stripe_subscription_id: "sub_admin_mcp_demo", url_hash: SecureRandom.hex(8),
        }])
      end
      ["workshop sponsorship", "workshop reimbursement sponsorship"].each do |purpose|
        item_description = "#{prefix} #{purpose}"
        next if Invoice.exists?(sponsor_id:, item_description:)

        Invoice.insert_all!([{
          sponsor_id:, creator_id: owner.id, item_description:, memo: "Community workshop season", due_date: now + 30.days,
          item_amount: 75_000, subtotal: 75_000, total: 75_000, aasm_state: "open_v2", status: "open",
        }])
      end
      refund_charge = AdminMcp::DemoProvider::INVOICE_REFUND_CHARGE
      unless Invoice.exists?(stripe_charge_id: refund_charge)
        refund_invoice_id = Invoice.insert_all!([{
          sponsor_id:, creator_id: owner.id, item_description: "#{prefix} settled invoice", due_date: now + 30.days,
          item_amount: 7_500, subtotal: 7_500, total: 7_500, aasm_state: "paid_v2", status: "paid", stripe_charge_id: refund_charge,
        }]).rows.sole.sole
        invoice = Invoice.find(refund_invoice_id)
        transaction_id = CanonicalTransaction.insert_all!([{
          hcb_code: invoice.hcb_code, memo: "#{prefix} invoice settlement", date: now.to_date, amount_cents: invoice.total,
        }]).rows.sole.sole
        CanonicalEventMapping.insert_all!([{ canonical_transaction_id: transaction_id, event_id: source.id }])
      end

      grant_purpose = "#{prefix} equipment card"
      CardGrantSetting.find_or_create_by!(event: source)
      cardholder_id = StripeCardholder.find_by(stripe_id: "ich_admin_mcp_demo")&.id ||
                      StripeCardholder.insert_all!([{ user_id: owner.id, stripe_id: "ich_admin_mcp_demo", stripe_name: owner.name }]).rows.sole.sole
      unless CardGrant.exists?(event_id: source.id, purpose: grant_purpose)
        grant_id = CardGrant.insert_all!([{
          event_id: source.id, user_id: owner.id, sent_by_id: owner.id, email: owner.email, purpose: grant_purpose,
          instructions: "Use only for classroom equipment", amount_cents: 25_000, expiration_at: Date.current + 45.days,
        }]).rows.sole.sole
        Ledger.insert_all!([{ card_grant_id: grant_id, primary: true }])
      end
      grant = CardGrant.find_by!(event_id: source.id, purpose: grant_purpose)
      reviewer_holder = contact.stripe_cardholder || StripeCardholder.find(
        StripeCardholder.insert_all!([{ user_id: contact.id, stripe_id: "ich_admin_mcp_demo_reviewer_#{contact.id}", stripe_name: contact.name }]).rows.sole.sole
      )
      unless StripeCard.exists?(stripe_id: AdminMcp::DemoProvider::STANDALONE_ACTIVATION_CARD)
        StripeCard.insert_all!([{
                                 event_id: source.id, stripe_cardholder_id: reviewer_holder.id, stripe_id: AdminMcp::DemoProvider::STANDALONE_ACTIVATION_CARD,
          stripe_status: "inactive", initially_activated: false, card_type: "physical", stripe_brand: "Visa",
          stripe_exp_month: "12", stripe_exp_year: "2099", last4: "0000", name: "#{prefix} physical activation card",
                               }])
      end
      %w[grant standalone].each do |kind|
        card_id = "ic_admin_mcp_demo_#{kind}"
        card = StripeCard.find_by(stripe_id: card_id) ||
               StripeCard.find(StripeCard.insert_all!([{
                 stripe_id: card_id, stripe_cardholder_id: cardholder_id, event_id: source.id, stripe_status: "active",
                 initially_activated: true, last4: "0000", name: "#{prefix} #{kind} card",
               }]).rows.sole.sole)
        if card.stripe_brand.nil?
          card.update_columns(card_type: :virtual, stripe_brand: "Visa", stripe_exp_month: "12", stripe_exp_year: "2099")
        end
        grant.update_columns(stripe_card_id: card.id) if kind == "grant" && grant.stripe_card_id.nil?
      end

      donation_memo = "#{prefix} community equipment donation"
      unless Donation.exists?(event_id: source.id, message: donation_memo)
        donation_id = Donation.insert_all!([{
          event_id: source.id, name: "Example Donor", message: donation_memo, email: "donor@example.com",
          aasm_state: "deposited", amount: 12_500, amount_received: 12_500, stripe_payment_intent_id: "pi_admin_mcp_demo",
        }]).rows.sole.sole
        donation = Donation.find(donation_id)
        item_id = Ledger::Item.insert_all!([{
          memo: donation_memo, datetime: now, amount_cents: donation.amount, status: "settled", settled_at: now,
          ct_count: 1, linked_object_type: donation.class.name, linked_object_id: donation.id,
        }]).rows.sole.sole
        Ledger::Mapping.insert_all!([{ ledger_id: source.ledger.id, ledger_item_id: item_id, on_primary_ledger: true }])
        transaction_id = CanonicalTransaction.insert_all!([{
          hcb_code: donation.hcb_code, memo: donation_memo, date: now.to_date, amount_cents: donation.amount, ledger_item_id: item_id,
        }]).rows.sole.sole
        CanonicalEventMapping.insert_all!([{ canonical_transaction_id: transaction_id, event_id: source.id }])
      end

      wire_memo = "#{prefix} international equipment vendor"
      unless Wire.exists?(event: source, memo: wire_memo)
        wire = Wire.new(event: source, ledger: source.ledger, user: contact, memo: wire_memo, payment_for: wire_memo, amount_cents: 24_500,
                        recipient_name: "Example Equipment Vendor", recipient_email: "wire@example.com", recipient_country: "CA",
                        bic_code: "DEMOCA00", account_number: "000000000", address_line1: "123 Example Avenue",
                        address_city: "Toronto", address_state: "ON", address_postal_code: "M5V 1A1", recipient_information: {})
        wire.save!(validate: false)
      end

      GSuite.find_or_create_by!(event: source, domain: "admin-mcp-demo.example.org")
      GSuite.find_or_create_by!(event: source, domain: "admin-mcp-demo-verify.example.org") do |workspace|
        workspace.aasm_state = "configuring"
        workspace.verification_key = "admin-mcp-demo"
      end
      unless CheckDeposit.exists?(event: source, created_by: owner, amount_cents: 5425)
        deposit_attributes = { event_id: source.id, created_by_id: owner.id, amount_cents: 5425, increase_status: "manual_submission_required" }
        deposit_id = CheckDeposit.insert_all!([deposit_attributes]).rows.sole.sole
        deposit = CheckDeposit.find(deposit_id)
        deposit.create_canonical_pending_transaction!(event: source, amount_cents: deposit.amount_cents, memo: "CHECK DEPOSIT", date: deposit.created_at)
      end

      source.card_grants.find_or_create_by!(purpose: "#{prefix} pending grant") do |grant|
        grant.assign_attributes(email: owner.email, sent_by: contact, amount_cents: 5000)
      end
      recipient_email = AdminMcp::DemoProvider::DEMO_RECIPIENT
      recipient = source.payment_recipients.find_or_create_by!(email: recipient_email, payment_model: IncreaseCheck.name) do |record|
        record.name = "Example Equipment Vendor"
        record.information = { address_line1: "123 Example Avenue", address_city: "San Francisco", address_state: "CA", address_zip: "94105" }
      end
      source.increase_checks.find_or_create_by!(memo: "#{prefix} outbound check") do |check|
        check.assign_attributes(user: contact, payment_recipient: recipient, amount: 1200, payment_for: "Workshop supplies")
      end
      AchTransfer.find_or_create_by!(event: source, payment_for: "#{prefix} realtime ACH") do |ach|
        ach.assign_attributes(creator: contact, amount: 1400, recipient_name: recipient.name, recipient_email:,
                              account_number: "000000000", routing_number: "000000000", bank_name: "Example Bank")
      end
      AchTransfer.find_or_create_by!(event: source, payment_for: AdminMcp::DemoProvider::REVERSAL_ACH) do |ach|
        ach.assign_attributes(creator: contact, amount: 1800, recipient_name: recipient.name, recipient_email:,
                              account_number: "000000000", routing_number: "000000000", bank_name: "Example Bank",
                              aasm_state: "deposited", column_id: "acht_adminmcpdemoreversal")
      end

      payment_attributes = { event_id: source.id, user_id: contact.id, amount_cents: 2200, recipient_name: recipient.name, recipient_email: }
      unless WiseTransfer.exists?(event: source, payment_for: "#{prefix} Wise")
        wise_attributes = payment_attributes.merge(ledger_id: source.ledger.id, currency: "GBP", aasm_state: "approved",
                                                   quoted_usd_amount_cents: 2900, recipient_country: "GB", payment_for: "#{prefix} Wise")
        wise = WiseTransfer.find(WiseTransfer.insert_all!([wise_attributes]).rows.sole.sole)
        wise.create_canonical_pending_transaction!(event: source, amount_cents: -2900, memo: "#{prefix} Wise", date: now.to_date)
      end
      unless PaypalTransfer.exists?(event: source, payment_for: "#{prefix} PayPal")
        paypal_attributes = payment_attributes.merge(payment_for: "#{prefix} PayPal", memo: "Synthetic manual payout", aasm_state: "pending")
        paypal = PaypalTransfer.find(PaypalTransfer.insert_all!([paypal_attributes]).rows.sole.sole)
        paypal.create_canonical_pending_transaction!(event: source, amount_cents: -2200, memo: "#{prefix} PayPal", date: now.to_date)
      end

      %w[retry reversal].each do |operation|
        report = Reimbursement::Report.find_or_create_by!(event: source, user: owner, name: "#{prefix} payout #{operation}") do |record|
          record.aasm_state = "reimbursed"
        end
        if operation == "retry" && report.payout_method.nil?
          entity = LegalEntity.create!(entity_type: :person, name: "#{prefix} synthetic payout")
          details = LegalEntity::PayoutMethod::Check.new(address_line1: "123 Example Avenue", address_city: "San Francisco",
                                                        address_state: "CA", address_postal_code: "94105")
          report.update!(legal_entity_payout_method: entity.payout_methods.create!(details:))
        end
        Reimbursement::PayoutHolding.find_or_create_by!(report:) do |holding|
          holding.assign_attributes(amount_cents: 2000, aasm_state: "failed")
        end
      end

      suggested_memo = "#{prefix} soldering supplies receipt"
      unless Receipt.exists?(user_id: owner.id, suggested_memo:)
        item = source.canonical_transactions.order(:id).first.ledger_item
        Receipt.insert_all!([{
          user_id: owner.id, receiptable_type: item.class.name, receiptable_id: item.id, suggested_memo:,
          extracted_merchant_name: "Example Electronics", extracted_total_amount_cents: 3_200, extracted_currency: "USD",
          extracted_date: now - 2.days, data_extracted: true,
        }])
      end

      transfers = Disbursement.where(source_event_id: source.id).where("name LIKE ?", "#{prefix} transfer %")
      [transfers.count, transfers.where(event_id: destination.id).count]
    end
    puts "Admin MCP demo ready: #{counts.first} disbursements (#{counts.last} for the supply-lab → robotics pair)"
  end
end
