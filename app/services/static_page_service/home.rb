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

    # The spending section's timeframes. nil is all time.
    TIMEFRAMES = {
      "Past 30 days" => 30.days,
      "Past year"    => 1.year,
      "All time"     => nil,
    }.freeze
    DEFAULT_TIMEFRAME = "Past 30 days"

    RECENT_TRANSACTION_PRELOADS = [:hcb_code, { primary_ledger: [{ event: { logo_attachment: :blob } }, { card_grant: :event }] }].freeze

    def self.timeframe(param) = param.presence_in(TIMEFRAMES.keys) || DEFAULT_TIMEFRAME

    def self.start_date(timeframe) = TIMEFRAMES[timeframe]&.ago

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

    def charges_this_month_count
      BreakdownEngine.card_charge_items(@current_user, start_date: Time.current.beginning_of_month, end_date: Time.current)
                     .where("ledger_items.amount_cents < 0")
                     .count
    end

    def any_card_transactions?
      return @any_card_transactions if defined?(@any_card_transactions)

      @any_card_transactions = Ledger::Item.card_charges_for_cardholder(@current_user.id).exists?
    end

    def recent_transactions
      @recent_transactions ||= self.class.card_transactions(@current_user).limit(RECENT_TRANSACTIONS_LIMIT).to_a
    end

    def missing_receipts_count
      @missing_receipts_count ||= @current_user.card_charges_missing_receipt.count
    end

    # Activated grants that can still be spent, newest first.
    def active_grants
      @active_grants ||= @current_user.card_grants.activated
                                      .includes(:stripe_card, :ledger, event: { logo_attachment: :blob })
                                      .order(created_at: :desc)
                                      .to_a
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
