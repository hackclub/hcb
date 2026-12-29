# frozen_string_literal: true

module StaticPageService
  # The data behind the new user homepage (the user_homepage_2026_12_16 flag):
  # an overview of the user's own card spending, across every organization
  # card and grant card in their name, beside their organizations and grants.
  #
  # "Card spending" throughout is net spending on the user's own cards:
  # pending and settled card charges, minus refunds. It leaves out declined
  # charges, reimbursements and transfers, and other people's cards.
  class Home
    ORGANIZATIONS_LIMIT = 6
    GRANTS_LIMIT = 3
    RECENT_TRANSACTIONS_LIMIT = 6

    # The spending section's timeframes, each giving its start (nil is all
    # time). "This month" is the default, so the breakdown adds up to the
    # "Spent in <month>" tile above it.
    TIMEFRAMES = {
      "This month"   => -> { Time.current.beginning_of_month },
      "Past 30 days" => -> { 30.days.ago },
      "Past year"    => -> { 1.year.ago },
      "All time"     => -> { nil },
    }.freeze
    DEFAULT_TIMEFRAME = "This month"

    # The spending tiles only show for someone who has used a card lately;
    # otherwise they'd be a row of zeros.
    RECENT_SPENDING_WINDOW = 90.days

    # A grant with money left that expires this soon becomes a to-do.
    GRANT_EXPIRY_WARNING = 7.days

    # The cardholder chain lets Ledger::ItemPolicy#cardholder? (behind each
    # row's popover link) answer without a query per row for non-members,
    # such as grant recipients.
    RECENT_TRANSACTION_PRELOADS = [
      :hcb_code,
      { primary_ledger: [{ event: { logo_attachment: :blob } }, { card_grant: :event }] },
      { linked_object: { stripe_card: { stripe_cardholder: :user } } },
    ].freeze

    def self.timeframe(param) = param.presence_in(TIMEFRAMES.keys) || DEFAULT_TIMEFRAME

    def self.start_date(timeframe) = TIMEFRAMES.fetch(timeframe).call

    # Every card charge on the user's cards, newest first, declined ones
    # included: a declined charge is often the one someone comes looking for.
    def self.card_transactions(user)
      Ledger::Item.card_charges_for_cardholder(user.id)
                  .where(status: %w[pending settled declined reversed])
                  .order(datetime: :desc, id: :desc)
                  .preload(*RECENT_TRANSACTION_PRELOADS)
    end

    def initialize(current_user:)
      @current_user = current_user
    end

    # Net card spending, in cents, from the start of this month.
    def spent_this_month_cents
      spent_cents(start_date: Time.current.beginning_of_month)
    end

    # Net card spending in the whole of last month.
    def spent_last_month_cents
      last_month = 1.month.ago
      spent_cents(start_date: last_month.beginning_of_month, end_date: last_month.end_of_month)
    end

    # Net card spending last month up to today's date in it, to compare this
    # month so far with like for like.
    def spent_last_month_to_date_cents
      last_month = 1.month.ago
      spent_cents(start_date: last_month.beginning_of_month, end_date: last_month)
    end

    def charges_this_month_count
      BreakdownEngine.card_charge_items(@current_user, start_date: Time.current.beginning_of_month, end_date: Time.current)
                     .where("ledger_items.amount_cents < 0")
                     .count
    end

    def any_card_transactions?
      return @any_card_transactions if defined?(@any_card_transactions)

      @any_card_transactions = Ledger::Item.card_charges_for_cardholder(@current_user.id).exists?
    end

    def recent_spending?
      return @recent_spending if defined?(@recent_spending)

      @recent_spending = any_card_transactions? &&
                         BreakdownEngine.card_charge_items(@current_user, start_date: RECENT_SPENDING_WINDOW.ago).exists?
    end

    def recent_transactions
      @recent_transactions ||= self.class.card_transactions(@current_user).limit(RECENT_TRANSACTIONS_LIMIT).to_a
    end

    def missing_receipts_count
      @missing_receipts_count ||= @current_user.card_charges_missing_receipt.count
    end

    # Card locking's state for the receipts to-do: :locked, :overdue (a
    # receipt is late, the lock isn't on yet), :due_soon (one is due within
    # CardLocking::WARNING_LEAD_TIME), or nil.
    def receipts_urgency
      return unless CardLocking.enabled?
      return :locked if @current_user.cards_locked?
      return :overdue if @current_user.card_locking_overdue_charges.exists?

      :due_soon if next_receipt_due_at&.<=(CardLocking::WARNING_LEAD_TIME.from_now)
    end

    def next_receipt_due_at
      return @next_receipt_due_at if defined?(@next_receipt_due_at)

      @next_receipt_due_at = CardLocking.enabled? ? @current_user.card_locking_next_due_at : nil
    end

    # Activated grants that can still be spent, newest first.
    def active_grants
      @active_grants ||= @current_user.card_grants.activated
                                      .includes(:stripe_card, :ledger, event: { logo_attachment: :blob })
                                      .order(created_at: :desc)
                                      .to_a
    end

    # Active grants with money left that expire within GRANT_EXPIRY_WARNING.
    def expiring_grants
      active_grants.select do |grant|
        grant.expiration_at.between?(Date.current, GRANT_EXPIRY_WARNING.from_now.to_date) && grant.balance_cents.positive?
      end
    end

    def grant_invitations
      @grant_invitations ||= @current_user.card_grants.not_activated.includes(:event).order(created_at: :desc).to_a
    end

    def any_grants?
      @current_user.card_grants.exists?
    end

    private

    def spent_cents(start_date:, end_date: Time.current)
      -BreakdownEngine.card_charge_items(@current_user, start_date:, end_date:).sum("ledger_items.amount_cents")
    end

  end
end
