# frozen_string_literal: true

module AdminMcp
  module DemoProvider
    SOURCE_SLUG = "admin-mcp-demo-supply-lab"
    DEMO_OWNER = "admin-mcp-demo@example.com"
    FIXTURE_LABEL = "Admin MCP Demo"
    ACTIVATION_APPLICATION = "#{FIXTURE_LABEL} activation applicant".freeze
    INVOICE_SPONSOR = "admin-mcp-demo-sponsor"
    REVERSAL_ACH = "#{FIXTURE_LABEL} reversal ACH".freeze
    INVOICE_REFUND_CHARGE = "ch_admin_mcp_demo_invoice_refund"
    DEMO_RECIPIENT = "payments@example.com"
    STANDALONE_ISSUED_PREFIX = "ic_admin_mcp_demo_issued_"
    STANDALONE_ACTIVATION_CARD = "ic_admin_mcp_demo_physical"
    SYNC = { "provider_mode" => "demo_adapter", "provider_sync" => "skipped_placeholder_credentials" }.freeze

    module_function

    def for_action?(name, target, parameters: {})
      case name
      when "issue_standalone_card"
        local_environment? && placeholder?(Stripe.api_key) && target&.slug == SOURCE_SLUG
      when "activate_standalone_card"
        local_environment? && placeholder?(Stripe.api_key) && target&.event&.slug == SOURCE_SLUG &&
          target.stripe_id == STANDALONE_ACTIVATION_CARD && target.physical?
      when "reissue_contract"
        local_environment? && placeholder?(Credentials.fetch(:DOCUSEAL)) && target.is_a?(Contract::FiscalSponsorship) &&
          target.external_id.blank? && target.contractable.is_a?(Event::Application) &&
          target.contractable.user.email == DEMO_OWNER && target.contractable.name.to_s.start_with?("#{FIXTURE_LABEL} ") &&
          target.parties.not_hcb.any? && target.parties.not_hcb.all? { |party| party.email == DEMO_OWNER }
      when "freeze_card_grant", "unfreeze_card_grant", "cancel_card_grant"
        card = target&.stripe_card
        card.present? && !card.canceled? && eligible?(card, Stripe.api_key)
      when "activate_card_grant", "lock_card", "unlock_card", "cancel_card", "refund_donation"
        eligible?(target, Stripe.api_key)
      when "create_invoice"
        local_environment? && placeholder?(Stripe.api_key) && target&.slug == SOURCE_SLUG &&
          target.sponsors.exists?(id: parameters["sponsor_id"], slug: INVOICE_SPONSOR, stripe_customer_id: nil)
      when "activate_event_application"
        local_environment? && placeholder?(Credentials.fetch(:DOCUSEAL)) &&
          target&.name == ACTIVATION_APPLICATION && target.user.email == DEMO_OWNER &&
          target.contract&.signed? && target.contract.external_id.nil?
      when "refund_invoice"
        eligible?(target, Stripe.api_key)
      when "create_sponsor", "update_sponsor", "delete_sponsor"
        event = target.is_a?(Event) ? target : target&.event
        current = target.is_a?(Sponsor) ? target : Sponsor.new(event:)
        local_environment? && placeholder?(Stripe.api_key) && event&.slug == SOURCE_SLUG &&
          current.stripe_customer_id.nil? && (current.new_record? || synthetic_sponsor?(current.attributes)) &&
          synthetic_sponsor?(current.attributes.merge(parameters))
      when "cancel_recurring_donation"
        eligible?(target, Stripe.api_key)
      when "approve_workspace", "verify_workspace"
        eligible?(target, Credentials.fetch(:GVERIFY))
      when "bulk_verify_workspaces"
        GSuite.verifying.includes(:event).any? { |workspace| for_action?("verify_workspace", workspace) }
      when "send_wire", "submit_check_deposit", "approve_check", "stop_check_payment", "send_real_time_ach",
           "retry_reimbursement_payout", "reverse_reimbursement_payout", "send_wise_transfer", "send_paypal_transfer"
        eligible?(target, Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY))
      when "reverse_ach_transfer"
        local_environment? && placeholder?(Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)) &&
          target&.event&.slug == SOURCE_SLUG && target.payment_for == REVERSAL_ACH && target.recipient_email == DEMO_RECIPIENT &&
          target.column_id == "acht_adminmcpdemoreversal" && target.may_reverse?
      else false
      end
    end

    def eligible?(target, key)
      return false unless local_environment?
      return false unless placeholder?(key)
      return false unless target&.event&.slug == SOURCE_SLUG

      case target
      when StripeCard
        (target.stripe_id.in?(%w[ic_admin_mcp_demo_grant ic_admin_mcp_demo_standalone]) ||
          (target.card_grant && target.stripe_id == "ic_admin_mcp_demo_grant_#{target.card_grant.id}")) &&
          target.stripe_cardholder&.stripe_id == "ich_admin_mcp_demo"
      when CardGrant
        target.user&.email == DEMO_OWNER && target.purpose.to_s.start_with?(FIXTURE_LABEL)
      when IncreaseCheck
        target.memo == "#{FIXTURE_LABEL} outbound check" && target.recipient_email == DEMO_RECIPIENT &&
          target.column_id.in?([nil, "chk_adminmcpdemoout#{target.id}"]) && target.payment_attempt.nil? &&
          target.reimbursement_payout_holding.nil? && target.employee_payment.nil? && !target.send_email_notification?
      when AchTransfer
        target.payment_for == "#{FIXTURE_LABEL} realtime ACH" && target.recipient_email == DEMO_RECIPIENT &&
          target.account_number == "000000000" && target.routing_number == "000000000" && target.payment_attempt.nil? &&
          target.employee_payment.nil? && !target.send_email_notification?
      when WiseTransfer, PaypalTransfer
        target.payment_for == "#{FIXTURE_LABEL} #{target.is_a?(WiseTransfer) ? 'Wise' : 'PayPal'}" &&
          target.recipient_email == DEMO_RECIPIENT && target.reimbursement_payout_holding.nil? &&
          target.payment_attempt.nil? && !target.try(:employee_payment)
      when Reimbursement::Report
        synthetic_payout?(target)
      when Wire
        target.memo == "Admin MCP Demo international equipment vendor" && target.recipient_email == "wire@example.com" &&
          target.bic_code == "DEMOCA00" && target.account_number == "000000000" &&
          target.column_id.nil? && target.payment_attempt.nil? && !target.send_email_notification?
      when Donation
        target.stripe_payment_intent_id == "pi_admin_mcp_demo"
      when RecurringDonation
        target.stripe_subscription_id == "sub_admin_mcp_demo"
      when Invoice
        target.stripe_charge_id == INVOICE_REFUND_CHARGE && target.sponsor.slug == INVOICE_SPONSOR
      when GSuite
        target.domain.in?(%w[admin-mcp-demo.example.org admin-mcp-demo-verify.example.org]) && target.remote_org_unit_id.nil?
      when CheckDeposit
        target.created_by&.email == DEMO_OWNER && target.amount_cents == 5425 && !target.front.attached? && !target.back.attached?
      else false
      end
    end

    def placeholder?(key)
      key.blank? || key.match?(/fake|placeholder|\.\.\./i)
    end

    def synthetic_sponsor?(attributes)
      attributes["name"].to_s.start_with?("#{FIXTURE_LABEL} ") &&
        attributes["contact_email"].to_s.match?(/\A[a-z0-9.+_-]+@example\.com\z/i)
    end

    def local_environment?
      return false unless Rails.env.development? || Rails.env.test?

      db = ActiveRecord::Base.connection_db_config
      [nil, "localhost", "127.0.0.1", "::1"].include?(db.configuration_hash[:host]) && (Rails.env.test? || db.database == "bank_development")
    end

    def synthetic_payout?(report)
      local_environment? && report.event&.slug == SOURCE_SLUG && report.user.email == DEMO_OWNER &&
        report.name.in?(["#{FIXTURE_LABEL} payout retry", "#{FIXTURE_LABEL} payout reversal"])
    end

    def change_card!(card, locking:, actor:)
      if locking
        card.update!(stripe_status: "inactive", last_frozen_by: actor)
      else
        card.update!(stripe_status: "active")
        card.card_grant.update!(one_time_use: false) if card.card_grant&.one_time_use?
      end
    end

    def issue_standalone_card!(event, actor:)
      actor = User.lock.find(actor.id)
      holder = actor.stripe_cardholder || StripeCardholder.find(
        StripeCardholder.insert_all!([{ user_id: actor.id, stripe_id: "ich_admin_mcp_demo_reviewer_#{actor.id}", stripe_name: actor.name }]).rows.sole.sole
      )
      attributes = {
        event_id: event.id, stripe_cardholder_id: holder.id, stripe_id: "#{STANDALONE_ISSUED_PREFIX}#{SecureRandom.hex(8)}",
        stripe_status: "active", initially_activated: true, card_type: "virtual", stripe_brand: "Visa",
        stripe_exp_month: "12", stripe_exp_year: "2099", last4: "0000",
      }
      StripeCard.find(StripeCard.insert_all!([attributes]).rows.sole.sole)
    end

    def activate_standalone_card!(card)
      card.update_columns(initially_activated: true, stripe_status: "active", updated_at: Time.current)
    end

    def reissue_contract!(contract, messages:)
      contract.mark_voided!(reissuing: true)
      replacement = contract.class.create!(contractable: contract.contractable, include_videos: contract.include_videos,
                                           prefills: contract.prefills, reissue_of: contract)
      contract.parties.not_hcb.each do |party|
        replacement.parties.create!(user: party.user, external_email: party.external_email, role: party.role)
      end
      replacement.mark_sent!(messages)
      replacement
    end

    def activate_grant!(grant)
      cardholder = StripeCardholder.find_by!(user: grant.user, stripe_id: "ich_admin_mcp_demo")
      attributes = {
        event_id: grant.event_id, stripe_cardholder_id: cardholder.id, stripe_id: "ic_admin_mcp_demo_grant_#{grant.id}",
        stripe_status: "active", initially_activated: true, card_type: "virtual", stripe_brand: "Visa",
        stripe_exp_month: "12", stripe_exp_year: "2099", last4: "0000",
      }
      grant.update!(stripe_card_id: StripeCard.insert_all!([attributes]).rows.sole.sole)
    end

    def cancel_card!(card, actor:)
      grant = card.card_grant
      if grant&.active?
        grant.zero!(requested_by: actor) if grant.balance.positive?
        grant.update!(status: :canceled)
      end
      card.update!(stripe_status: "canceled")
    end

    def change_column_transfer!(action_name, transfer, actor:)
      case action_name
      when "approve_check"
        transfer.update!(column_id: "chk_adminmcpdemoout#{transfer.id}", column_status: :issued)
        transfer.mark_approved!(actor)
      when "stop_check_payment"
        raise ArgumentError, "Check is not an issued demo check" unless transfer.column_id == "chk_adminmcpdemoout#{transfer.id}" && transfer.can_stop?

        transfer.update!(column_status: :stopped)
      when "send_real_time_ach"
        transfer.mark_in_transit
        transfer.update!(column_id: "rttr_adminmcpdemo#{transfer.id}", processor: actor)
      end
    end

    def reverse_payout!(report, holding, actor:)
      raise ArgumentError, "Only an isolated failed demo payout can be reversed" unless report.reimbursed? && holding.payout_transfer.nil? && !holding.expense_payouts.exists?

      holding.mark_reversed!
      holding.canonical_pending_transaction.decline!
      report.mark_reversed!(reversed_by: actor)
    end

    def reverse_ach!(transfer, reason:, actor:)
      transfer.update!(reversal_column_id: "acht_adminmcpdemoreversed#{transfer.id}")
      transfer.create_activity(key: "ach_transfer.reversed", owner: actor, parameters: { reason: })
    end

    def refund!(donation, amount:, actor:)
      raise ArgumentError, "Refund amount must be positive and no greater than the donation" unless amount.is_a?(Integer) && amount.positive? && amount <= donation.amount_received

      donation.mark_refunded!(actor, amount)
      donation.canonical_pending_transactions.find_each { |transaction| transaction.update!(fronted: false) }
      donation.canonical_transactions.each do |transaction|
        transaction.fee&.update!(amount_cents_as_decimal: 0, reason: :donation_refunded)
      end
    end

  end
end
