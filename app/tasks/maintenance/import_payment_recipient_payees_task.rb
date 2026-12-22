# frozen_string_literal: true

module Maintenance
  # Imports the old transfer system's recipients as payees: one managed legal
  # entity per email per event, with one payout method per distinct set of
  # details that money successfully went out on. A payee none of whose details
  # import is left without a legal entity. Each managed entity is linked to the
  # recipient's own legal entity when that's unambiguous; see
  # #link_to_recipient_legal_entity.
  class ImportPaymentRecipientPayeesTask < MaintenanceTasks::Task
    include LegalEntity::Linking

    # Every transfer on these events is a payout HCB sends itself, so none of
    # their recipients were ever in an org's address book.
    INTERNAL_EVENT_IDS = [EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING].freeze

    # payment_model => states in which the money left
    SENT_STATES = {
      AchTransfer   => %w[in_transit deposited],
      IncreaseCheck => %w[approved],
      Wire          => %w[approved deposited],
    }.freeze

    # A check in any of these Column states came back, or is coming back,
    # uncashed. IncreaseCheck.canceled doesn't cover them: they stay in transit.
    RETURNED_CHECK_STATUSES = %w[
      pending_first_return first_return pending_reclear pending_second_return second_return
      user_initiated_return_submitted user_initiated_returned
    ].freeze

    # A mailed check that never reached the address.
    UNDELIVERED_CHECK_STATUSES = %w[returned_to_sender failed].freeze

    # payment_model => its column on Reimbursement::PayoutHolding
    REIMBURSEMENT_PAYOUT_COLUMNS = {
      AchTransfer   => :ach_transfer_id,
      IncreaseCheck => :increase_check_id,
      Wire          => :wire_id,
    }.freeze

    # payment_model => its column for who created the transfer
    CREATOR_COLUMNS = {
      AchTransfer   => :creator_id,
      IncreaseCheck => :user_id,
      Wire          => :user_id,
    }.freeze

    # A payee is skipped on every later run, so a payout method left behind
    # isn't retried. Reported so a temporary failure (a Column outage shows up
    # as a validation error, via HasWireRecipient#bank_country) gets noticed.
    class PayoutMethodLeftBehind < StandardError; end

    # What one bad record can raise: details that can't be decrypted, or a
    # database error. Anything else is a bug, and stops the run.
    RECORD_ERRORS = [Lockbox::Error, ActiveRecord::ActiveRecordError].freeze

    # Saved on the original wire for that one payment; create_transfer sets its own.
    PER_WIRE_INFORMATION = %w[purpose_code remittance_info].freeze

    def collection
      Event.unscope(:order)
           .where(id: PaymentRecipient.unscoped.select(:event_id))
           .where.not(id: INTERNAL_EVENT_IDS)
    end

    def process(event)
      recipients_by_email = recipients_to_import(event)
      return if recipients_by_email.empty?

      sent = sent_transfers(event, recipients_by_email.values.flatten)
      names_paid = names_paid_by_email(event)
      recipients_by_email.each do |email, recipients|
        transfers = recipients.flat_map { |recipient| sent.fetch(recipient.id, []) }
                              .select { |transfer| sent_to?(transfer, email) }
        import(event, email, recipients, transfers.sort_by(&:created_at).reverse, names_paid.fetch(email, []))
      end
    end

    private

    # A saved recipient can be edited to someone else's email and details, and
    # it's grouped by its current email, so a transfer it sent earlier may
    # have gone to someone else entirely. Only the transfer's own email says
    # who it paid; one with none can't be attributed and is left behind.
    def sent_to?(transfer, email)
      return true if transfer.recipient_email.present? && normalize(transfer.recipient_email) == email

      # No addresses in the log: the ids on the line are enough to look them up.
      skipped(transfer, transfer.recipient_email.present? ? "sent to a different email than its recipient has now" : "sent with no email")
    end

    def recipients_to_import(event)
      recipients = PaymentRecipient.unscoped.where(event:).to_a.select { |recipient| recipient.email.present? }

      # An existing payee owns its email, and skipping it keeps re-runs idempotent
      # (and cheap: it's checked before anything else is loaded). Compared
      # loosely, since payees saved before email normalization may not be lowercase.
      existing_emails = event.payees.pluck(Arel.sql("lower(btrim(email))")).to_set
      recipients.reject! { |recipient| existing_emails.include?(normalize(recipient.email)) }

      system = system_generated_ids(recipients)
      recipients.reject { |recipient| system.include?(recipient.id) }
                .group_by { |recipient| normalize(recipient.email) }
    end

    def normalize(email)
      email.strip.downcase
    end

    # Recipients written behind payouts HCB sends itself (contractor payments,
    # reimbursements, payroll), which were never in the org's address book.
    # One such transfer rules out the whole recipient, whatever else used it.
    #
    # Every kind of transfer is checked for every recipient. A recipient's
    # payment_model only names the last kind of transfer that used it (and
    # older recipients have none), so it can't say where to look. A transfer
    # the system user made counts even with nothing pointing at it: that's a
    # payout whose record of what it paid was lost.
    def system_generated_ids(recipients)
      recipient_ids = recipients.map(&:id)

      SENT_STATES.keys.flat_map do |model|
        transfers = model.where(payment_recipient_id: recipient_ids)
        transfers.where(id: Payment::Attempt.with_deleted.where(payout_type: model.name).select(:payout_id))
                 .or(transfers.where(id: Employee::Payment.where(payout_type: model.name).select(:payout_id)))
                 .or(transfers.where(id: Reimbursement::PayoutHolding.select(REIMBURSEMENT_PAYOUT_COLUMNS[model])))
                 .or(transfers.where(CREATOR_COLUMNS[model] => User::SYSTEM_USER_ID))
                 .distinct
                 .pluck(:payment_recipient_id)
      end.to_set
    end

    # The event's transfers of one kind that money successfully went out on.
    def sent(model, event)
      sent = model.where(event_id: event.id, aasm_state: SENT_STATES[model])
      sent = sent.where.not(id: unsent_checks) if model == IncreaseCheck
      # A reversed ACH stays deposited, whatever the reason it was pulled back
      # for (an incorrect account among them).
      sent = sent.where(reversal_column_id: nil) if model == AchTransfer
      sent
    end

    # Transfers money successfully went out on, by recipient id.
    # A recipient's saved details are overwritten by every new transfer, even
    # one that later bounces, so each transfer's own details are what was paid.
    def sent_transfers(event, recipients)
      recipient_ids = recipients.map(&:id)

      SENT_STATES.keys.flat_map { |model| sent(model, event).where(payment_recipient_id: recipient_ids).to_a }
                 .group_by(&:payment_recipient_id)
    end

    # The name on every transfer the event successfully sent, by the email it
    # was sent to. Not only the transfers being imported: a saved recipient
    # that was since given another email, and a transfer with no saved
    # recipient at all, still say what name the email was paid under.
    def names_paid_by_email(event)
      SENT_STATES.keys.flat_map { |model| sent(model, event).where.not(recipient_email: [nil, ""]).pluck(:recipient_email, :recipient_name) }
                 .group_by { |email, _name| normalize(email) }
                 .transform_values { |paid| paid.map(&:last) }
    end

    # A stopped, returned or undelivered check stays approved. Subqueries, so a
    # NULL status (every Increase check has no Column status) doesn't exclude it.
    def unsent_checks
      IncreaseCheck.canceled
                   .or(IncreaseCheck.where(column_status: RETURNED_CHECK_STATUSES))
                   .or(IncreaseCheck.where(column_delivery_status: UNDELIVERED_CHECK_STATUSES))
                   .select(:id)
    end

    def import(event, email, recipients, transfers, names_paid)
      # The legal entity's name is sent to TaxBandits, so it can't be empty.
      name = latest_name(recipients) || email

      ActiveRecord::Base.transaction do
        # recipients_to_import looked for existing payees before this
        # transaction, so a second run of this task on the same event could
        # have imported this email since. One event at a time, then look again.
        lock_import_of(event)
        next if event.payees.where("lower(btrim(email)) = ?", email).exists?

        legal_entity = nil

        # Rolled back as a whole if nothing imports, so no empty legal entity
        # (or its PaperTrail history) is left behind.
        ActiveRecord::Base.transaction(requires_new: true) do
          candidate = LegalEntity.create!(managing_event: event, name:)

          imported = 0
          payout_details_for(transfers).each do |transfer, (details_class, attributes)|
            imported += 1 if create_payout_method(candidate, details_class, attributes, transfer, default: imported.zero?)
          end

          raise ActiveRecord::Rollback if imported.zero?

          legal_entity = candidate
        end

        event.payees.create!(display_name: name, email:, legal_entity:, imported_at: Time.current)

        link_to_recipient_legal_entity(legal_entity, email, names_paid) if legal_entity
      end
    end

    # Links the managed entity to the recipient's own legal entity, so that it
    # shares the tax form the Tax1099 backfill put there (or one they fill in
    # later). Only when the name on every transfer the event sent to the email
    # confirms the one candidate: a link can't be changed, so anything less
    # certain (several candidates, a business paid under a person's name,
    # transfers sent under different names) is left for an admin to link from
    # the "Needs tax link" queue on /admin/legal_entities. A recipient whose
    # only entity is a personal one with no name (often an account created
    # here) gives an admin nothing to confirm, so it's left out of the queue
    # and the recipient chooses when they're next paid.
    #
    # The names come from the sent transfers themselves, not the saved
    # recipient: every new transfer overwrites the recipient's name and email,
    # including one that was never sent, which mustn't decide whose TIN this is.
    def link_to_recipient_legal_entity(legal_entity, email, names_paid)
      # A savepoint, so neither a user that can't be created nor a refused link
      # loses the payee and payout methods.
      ActiveRecord::Base.transaction(requires_new: true) do
        User.find_or_create_by!(email:)
        candidates = legal_entity.tax_link_candidates

        reason = if candidates.size != 1
                   "#{candidates.size} candidate legal entities"
                 elsif names_paid.empty? || !names_paid.all? { |name| LegalEntity.names_match?(name, candidates.sole.name) }
                   "sent transfers' names don't all match #{candidates.sole.public_id}"
                 end

        if reason
          left_unlinked(legal_entity, reason)
        else
          link_managed_legal_entity!(legal_entity, tax_legal_entity: candidates.sole)
        end
      end
    rescue ActiveRecord::RecordInvalid => e
      # A refused link's reason is one of a few fixed sentences. Another
      # record's message can quote what was typed (a user's email, say), so
      # only what was invalid is logged.
      reason = e.record.is_a?(LegalEntity) ? e.message : "#{e.record.class.name} is invalid (#{e.record.errors.attribute_names.join(', ')})"
      left_unlinked(legal_entity, reason)
    end

    # Held until the surrounding transaction ends. Only this task takes it, so
    # it never waits on (or blocks) anything else that touches the event.
    def lock_import_of(event)
      key = Zlib.crc32("import_payment_recipient_payees:#{event.id}")
      ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql(["SELECT pg_advisory_xact_lock(?)", key]))
    end

    def left_unlinked(legal_entity, reason)
      Rails.logger.info("[ImportPaymentRecipientPayees] #{legal_entity.public_id} left for an admin to link: #{reason}")
    end

    # Every transfer overwrites its recipient's name, so the most recently
    # updated recipient carries the most recent one.
    def latest_name(recipients)
      recipients.sort_by(&:updated_at).reverse.filter_map { |recipient| recipient.name.presence }.first
    end

    # Newest transfer first, one per distinct set of details. The account
    # holder's name isn't part of what makes details distinct: the same account
    # under two spellings is one method, carrying the newest spelling.
    def payout_details_for(transfers)
      transfers.filter_map { |transfer| (details = read_details(transfer)) && [transfer, details] }
               .uniq { |_transfer, (details_class, attributes)| [details_class, attributes.except(:recipient_name)] }
    end

    # Details that don't make a payout method are logged, reported and left behind.
    def create_payout_method(legal_entity, details_class, attributes, transfer, default:)
      service = LegalEntity::PayoutMethodService::Update.new(
        legal_entity:,
        details_type: details_class.name,
        details_attrs: attributes,
        make_default: default
      )

      # A savepoint, so a database error here can't abort the rest of the import.
      return true if ActiveRecord::Base.transaction(requires_new: true) { service.run }

      payout_method_left_behind(transfer, PayoutMethodLeftBehind.new(service.error_messages.to_sentence))
    rescue *RECORD_ERRORS => e
      payout_method_left_behind(transfer, unreadable_record(e))
    end

    # The transfer's details, or nil (logged and reported) when they can't be
    # read, so one bad transfer is left behind instead of stopping the run on
    # its event at every resume.
    def read_details(transfer)
      if transfer.is_a?(Wire) && !transfer.recipient_information.nil? && !transfer.recipient_information.is_a?(Hash)
        payout_method_left_behind(transfer, PayoutMethodLeftBehind.new("recipient_information is a #{transfer.recipient_information.class.name}, not a Hash"))
        return
      end

      detail_attributes(transfer)
    rescue *RECORD_ERRORS => e
      payout_method_left_behind(transfer, unreadable_record(e))
      nil
    end

    # Only the error's class is logged and reported. A database error's message
    # can quote the row it failed on, which here is someone's address or bank
    # details.
    def unreadable_record(error)
      PayoutMethodLeftBehind.new(error.class.name)
    end

    def payout_method_left_behind(transfer, error)
      Rails.error.report(error, handled: true, severity: :warning, context: {
                           transfer_type: transfer.class.name,
                           transfer_id: transfer.id,
                           payment_recipient_id: transfer.payment_recipient_id,
                           event_id: transfer.event_id,
                         })

      skipped(transfer, error.message)
    end

    def skipped(transfer, reason)
      Rails.logger.warn("[ImportPaymentRecipientPayees] #{transfer.class.name} #{transfer.id} (PaymentRecipient #{transfer.payment_recipient_id}) left behind: #{reason}")

      false
    end

    def detail_attributes(transfer)
      case transfer
      when AchTransfer
        [LegalEntity::PayoutMethod::AchTransfer, {
          account_number: transfer.account_number,
          routing_number: transfer.routing_number
        }]
      when IncreaseCheck
        [LegalEntity::PayoutMethod::Check, {
          address_line1: transfer.address_line1,
          address_line2: transfer.address_line2,
          address_city: transfer.address_city,
          address_state: transfer.address_state,
          address_postal_code: transfer.address_zip
        }]
      when Wire
        [LegalEntity::PayoutMethod::Wire, {
          # The account holder, which can differ between one email's accounts;
          # without it create_transfer falls back to the payee's single name.
          recipient_name: transfer.recipient_name,
          account_number: transfer.account_number,
          bic_code: transfer.bic_code,
          address_line1: transfer.address_line1,
          address_line2: transfer.address_line2,
          address_city: transfer.address_city,
          address_state: transfer.address_state,
          address_postal_code: transfer.address_postal_code,
          recipient_country: transfer.recipient_country,
          recipient_information: (transfer.recipient_information || {}).except(*PER_WIRE_INFORMATION)
        }]
      end
    end

  end
end
