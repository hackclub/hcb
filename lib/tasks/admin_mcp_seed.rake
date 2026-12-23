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
          AchTransfer.insert_all!([{
            event_id: event.id, ledger_id: event.ledger.id, creator_id: owner.id, aasm_state: "pending",
            recipient_name: "Example Supply Vendor", recipient_email: "vendor@example.com",
            amount: number * 9_500, payment_for:, bank_name: "Synthetic Bank", created_at: now - number.hours,
          }])
        end

        name = "#{prefix} workshop reimbursement #{number}"
        unless Reimbursement::Report.exists?(event_id: event.id, name:)
          report = Reimbursement::Report.insert_all!([{
            event_id: event.id, user_id: owner.id, name:, aasm_state: "submitted", currency: "USD", submitted_at: now - number.hours,
          }]).rows.sole.sole
          Reimbursement::Expense.insert_all!([{
            reimbursement_report_id: report, expense_number: 1, aasm_state: "pending", description: "Workshop supplies",
            value: number * 32, amount_cents: number * 3_200,
          }])
        end

        memo = "#{prefix} workshop check #{number}"
        unless Check.exists?(lob_address_id: address_id, memo:)
          Check.insert_all!([{
            lob_address_id: address_id, creator_id: owner.id, aasm_state: "scheduled", memo:,
            amount: number * 4_500, send_date: now + number.days,
          }])
        end

        name = "#{prefix} applicant #{number}"
        next if Event::Application.exists?(user_id: owner.id, name:)

        Event::Application.insert_all!([{
          user_id: owner.id, name:, description: "Student-led community technology workshops",
          accessibility_notes: "Step-free venue", annual_budget_cents: number * 200_000, team_size: 4 + number,
          aasm_state: "submitted", submitted_at: now - number.days,
        }])
      end

      application = Event::Application.find_by!(user_id: owner.id, name: "#{prefix} applicant 1")
      unless application.contract
        Contract::FiscalSponsorship.insert_all!([{
          contractable_id: application.id, contractable_type: application.class.name, aasm_state: "pending", include_videos: false,
        }])
      end
      sponsor_id = Sponsor.find_by(slug: "admin-mcp-demo-sponsor")&.id ||
                   Sponsor.insert_all!([{ name: "#{prefix} Sponsor", event_id: source.id, slug: "admin-mcp-demo-sponsor", contact_email: "sponsor@example.com" }]).rows.sole.sole
      item_description = "#{prefix} workshop sponsorship"
      unless Invoice.exists?(sponsor_id:, item_description:)
        Invoice.insert_all!([{
          sponsor_id:, creator_id: owner.id, item_description:, memo: "Community workshop season", due_date: now + 30.days,
          item_amount: 75_000, subtotal: 75_000, total: 75_000, aasm_state: "open_v2",
        }])
      end

      grant_purpose = "#{prefix} equipment card"
      unless CardGrant.exists?(event_id: source.id, purpose: grant_purpose)
        grant_id = CardGrant.insert_all!([{
          event_id: source.id, user_id: owner.id, sent_by_id: owner.id, email: owner.email, purpose: grant_purpose,
          instructions: "Use only for classroom equipment", amount_cents: 25_000, expiration_at: Date.current + 45.days,
        }]).rows.sole.sole
        Ledger.insert_all!([{ card_grant_id: grant_id, primary: true }])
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
