# frozen_string_literal: true

module Api
  class V3 < Grape::API
    include Grape::Kaminari

    version "v3", using: :path
    prefix :api
    format :json
    default_format :json

    helpers do
      def public_id_resource!(ivar_name, param_key, model, not_found_message)
        return instance_variable_get(ivar_name) if instance_variable_defined?(ivar_name)

        instance_variable_set(ivar_name, model.find_by_public_id!(params[param_key]))
      rescue ActiveRecord::RecordNotFound
        error!({ message: not_found_message }, 404)
      end

      def orgs
        @orgs ||= begin
          base = Event.indexable.by_category(params[:category])
          paginate(
            Event.where(id: base.select(:id))
                 .includes(:event_tags, :plan, :ledger, users: { profile_picture_attachment: :blob })
                 .with_attached_logo.with_attached_donation_header_image.with_attached_background_image
                 .order(created_at: :asc)
          )
        end
      end

      def activities
        # SQL mirror of `PublicActivity::Activity#serialized_event_id`:
        # when `recipient_type='Event'`, filter on `recipient_id`;
        # otherwise (including NULL recipient_type) fall back to
        # `event_id`. Must stay in sync with that method and with
        # `Api::ActivityPolicy#show?` — they all gate the same data.
        indexable_event_ids = Event.indexable.select(:id)
        @activities ||= paginate(
          PublicActivity::Activity
            .where(recipient_type: "Event", recipient_id: indexable_event_ids)
            .or(
              PublicActivity::Activity
                .where("recipient_type IS DISTINCT FROM 'Event'")
                .where(event_id: indexable_event_ids)
            )
            .order(created_at: :desc)
        )
      end

      def org
        @org ||=
          begin
            id = params[:organization_id]
            event ||= Event.transparent.find_by_public_id id # by public id (ex. org_1234). Will NOT error if not found
            event ||= Event.transparent.friendly.find_by_friendly_id id # by slug. Will error if not found
          end
      rescue ActiveRecord::RecordNotFound
        error!({ message: "Organization not found." }, 404)
      end

      def ledger_items(query = {})
        ::Ledger::Query.new(
          "$and" => [
            query,
            { "$or" => [
              { amount_cents: { "$ne" => 0 } },
              { status: { "$in" => %w[settled pending reversed] } }
            ]
}
          ]
        ).execute(ledgers: [org.ledger], preloads: [:canonical_transactions, :canonical_pending_transactions])
      end

      def transactions
        @transactions ||=
          if ledger_engine?
            paginate(ledger_items).map { |item| Models::LedgerTransaction.new(item) }
          else
            # TODO: this can be optimized
            pending = PendingTransactionEngine::PendingTransaction::All.new(event_id: org.id).run
            settled = TransactionGroupingEngine::Transaction::All.new(event_id: org.id).run

            combined = paginate(Kaminari.paginate_array(pending + settled))
            combined.map(&:local_hcb_code)
          end
      end

      def transaction
        public_id_resource!(:@transaction, :transaction_id, HcbCode, "Transaction not found.")
      end

      def card_charges
        @card_charges ||=
          if ledger_engine?
            # The ledger tags force captures (HCB-601) with linked_object_type
            # "CardCharge" too, but Models::CardCharge's default scope is
            # HCB-600 only. Narrow the relation before paginating, or the
            # pagination headers count rows that get dropped from the body.
            items = paginate(
              ledger_items(linked_object_type: { "$eq" => "CardCharge" })
                .where(id: Models::CardCharge.select(:ledger_item_id))
            )
            charges = Models::CardCharge.where(ledger_item_id: items.map(&:id)).index_by(&:ledger_item_id)

            items.map { |item| charges[item.id] }
          else
            # TODO: this can be optimized
            pending = PendingTransactionEngine::PendingTransaction::All.new(event_id: org.id).run
            settled = TransactionGroupingEngine::Transaction::All.new(event_id: org.id).run

            combined = pending + settled
            combined.select! { |t| t.local_hcb_code.type == :card_charge }
            combined = paginate(Kaminari.paginate_array(combined))
            combined.map do |t|
              Models::CardCharge.find_by_hcb_code(t.hcb_code)
            end
          end
      end

      def card_charge
        public_id_resource!(:@card_charge, :card_charge_id, Models::CardCharge, "Card charge not found.")
      end

      def donations
        @donations ||= paginate(org.donations.not_pending.order(created_at: :desc))
      end

      def donation
        public_id_resource!(:@donation, :donation_id, Donation, "Donation not found.")
      end

      def transfers
        @transfers ||= paginate(org.disbursements)
      end

      def transfer
        public_id_resource!(:@transfer, :transfer_id, Disbursement, "Transfer not found.")
      end

      def ach_transfers
        @ach_transfers ||= paginate(org.ach_transfers.order(created_at: :desc))
      end

      def ach_transfer
        public_id_resource!(:@ach_transfer, :ach_transfer_id, AchTransfer, "ACH transfer not found.")
      end

      def invoices
        @invoices ||= paginate(org.invoices.order(created_at: :desc))
      end

      def invoice
        public_id_resource!(:@invoice, :invoice_id, Invoice, "Invoice not found.")
      end

      def checks
        @checks ||= paginate(org.checks.order(created_at: :desc))
      end

      def check
        public_id_resource!(:@check, :check_id, Check, "Check not found.")
      end

      def cards
        @cards ||= paginate(org.stripe_cards.order(created_at: :desc))
      end

      def card
        public_id_resource!(:@card, :card_id, StripeCard, "Card not found.")
      end

      def wire_transfers
        @wire_transfers ||= paginate(org.wires.order(created_at: :desc))
      end

      def wire_transfer
        public_id_resource!(:@wire_transfer, :wire_transfer_id, Wire, "Wire transfer not found.")
      end

      def wise_transfers
        @wise_transfers ||= paginate(org.wise_transfers.order(created_at: :desc))
      end

      def wise_transfer
        public_id_resource!(:@wise_transfer, :wise_transfer_id, WiseTransfer, "Wise transfer not found.")
      end

      def check_deposits
        @check_deposits ||= paginate(org.check_deposits.order(created_at: :desc))
      end

      def check_deposit
        public_id_resource!(:@check_deposit, :check_deposit_id, CheckDeposit, "Check deposit not found.")
      end

      def reimbursed_expenses
        @reimbursed_expenses ||= paginate(Reimbursement::ExpensePayout.where(event: org).order(created_at: :desc))
      end

      def reimbursed_expense
        public_id_resource!(:@reimbursed_expense, :reimbursed_expense_id, Reimbursement::ExpensePayout, "Reimbursed expense not found.")
      end

      def hcb_fees
        @hcb_fees ||= paginate(org.bank_fees.order(created_at: :desc))
      end

      def hcb_fee
        public_id_resource!(:@hcb_fee, :hcb_fee_id, BankFee, "HCB fee not found.")
      end

      def activity
        public_id_resource!(:@activity, :activity_id, PublicActivity::Activity, "Activity not found.")
      end

      # FOR TYPE EXPANSION
      def type_expansion(expand: [], hide: [])
        {
          expand: (params[:expand] || []) + expand,
          hide: (params[:hide] || []) + hide,
          ledger: ledger_engine?
        }
      end

      def ledger_engine?
        return @ledger_engine if defined?(@ledger_engine)

        @ledger_engine = Models::LedgerTransaction.requested?(request)
      end

      params :expand do
        # TODO: it see like the `Array` type is broken. It won't show on Stoplight
        optional :expand,
                 types: [String, Array[String]],
                 # TODO: this `coerce_with` is temporarily really messy because it needs to handle both processing strings and arrays of strings
                 coerce_with: ->(x) {
                   [x].flatten.compact.map { |type| type.split(",") }
                      .flatten.map { |type| type.strip.underscore }
                 },
                 desc: "Object types to expand in the API response (separated by commas)"

        optional :hide,
                 types: [String, Array[String]],
                 # TODO: this `coerce_with` is temporarily really messy because it needs to handle both processing strings and arrays of strings
                 coerce_with: ->(x) {
                   [x].flatten.compact.map { |type| type.split(",") }
                      .flatten.map { |type| type.strip.underscore }
                 },
                 documentation: { hidden: true }
      end
    end

    mount Directory

    desc "Flavor text!" do
      summary "Flavor text!"
      failure [[404]]
      hidden true
    end
    get :flavor do
      {
        flavor: FlavorTextService.new.generate
      }
    end

    desc "Git" do
      summary "Get the commit hash of the latest build."
      failure [[404]]
      hidden true
    end
    get :git do
      {
        commit_time: Build.timestamp,
        commit_hash: Build.commit_hash
      }
    end

    desc "Return a list of transparent organizations" do
      summary "Get a list of transparent organizations"
      detail "Returns a list of organizations in <a href='https://blog.hcb.hackclub.com/posts/transparent-finances-optional-feature-151427'><strong>Transparency Mode</strong></a> that have opted in to public listing."
      failure [[404]]
      is_array true
      produces ["application/json"]
      consumes ["application/json"]
      success Entities::Organization
      tags ["Organizations"]
      nickname "list-transparent-organizations"
    end
    params do
      use :pagination, per_page: 50, max_per_page: 100
      use :expand
      optional :category, type: String, desc: "Filter organizations by category", values: ["hack_club_hq", "robotics_team", "hackathon", "hack_club", "climate"]
    end
    get :organizations do
      present orgs, with: Api::Entities::Organization, **type_expansion(expand: %w[organization user])
    end

    desc "Return a list of recent activities" do
      summary "Get a list of recent activities on transparent HCB organizations"
      detail "Returns a list of recent activities from all HCB organizations that are in <a href='https://blog.hcb.hackclub.com/posts/transparent-finances-optional-feature-151427'><strong>Transparency Mode</strong></a> and have opted in to public listing."
      failure [[404]]
      is_array true
      produces ["application/json"]
      consumes ["application/json"]
      success Entities::Activity
      tags ["Activities"]
      nickname "list-activities"
    end
    params do
      use :pagination, per_page: 50, max_per_page: 100
      use :expand
    end
    get :activities do
      present activities, with: Api::Entities::Activity, **type_expansion(expand: %w[organization transaction])
    end

    resource :organizations do
      desc "Return a transparent organization" do
        summary "Get a single organization"
        detail "The organization must be in <a href='https://blog.hcb.hackclub.com/posts/transparent-finances-optional-feature-151427'><strong>Transparency Mode</strong></a>."
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Organization
        failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
        tags ["Organizations"]
        nickname "get-a-single-organization"
      end
      params do
        requires :organization_id, type: String, desc: "Organization ID or slug."
        use :expand
      end
      route_param :organization_id do
        get do
          begin
            Authz.for(nil).authorize!(org, to: :show?, namespace: Authz::Api)
            present org, with: Api::Entities::Organization, **type_expansion(expand: %w[organization user])
          rescue ActiveRecord::RecordNotFound, ArgumentError
            error!({ message: "Organization not found." }, 404)
          end
        end

        resource :transactions do
          desc "Return a list of transactions" do
            summary "List an organization's transactions"
            detail "Transaction represent a line item on an Organization's ledger. There are various <em>types</em> of transaction (see the <em>type</em> below).<br/><br/>"
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Transaction
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Transactions"]
            nickname "list-an-organizations-transactions"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :transactions?, namespace: Authz::Api)
            present transactions, with: Api::Entities::Transaction, **type_expansion(expand: %w[transaction]), org:
          end
        end

        resource :card_charges do
          desc "Return a list of card charges" do
            summary "List an organization's card charges"
            detail "Transactions created using an HCB card."
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::CardCharge
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Card Charges"]
            nickname "list-an-organizations-card-charges"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :card_charges?, namespace: Authz::Api)
            present card_charges, with: Api::Entities::CardCharge, **type_expansion(expand: %w[card_charge])
          end
        end

        resource :donations do
          desc "Return a list of donations" do
            summary "List an organization's donations"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Donation
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Donations"]
            nickname "list-an-organizations-donations"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :donations?, namespace: Authz::Api)
            present donations, with: Api::Entities::Donation, **type_expansion(expand: %w[donation])
          end
        end

        resource :transfers do
          desc "Return a list of transfers" do
            summary "List an organization's transfers"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Transfer
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Transfers"]
            nickname "list-an-organizations-transfers"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :transfers?, namespace: Authz::Api)
            present transfers, with: Api::Entities::Transfer, **type_expansion(expand: %w[transfer])
          end
        end

        resource :wire_transfers do
          desc "Return a list of wire transfers" do
            summary "List an organization's wire transfers"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::WireTransfer
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Wire Transfers"]
            nickname "list-an-organizations-wire-transfers"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :wire_transfers?, namespace: Authz::Api)
            present wire_transfers, with: Api::Entities::WireTransfer, **type_expansion(expand: %w[wire_transfer])
          end
        end

        resource :wise_transfers do
          desc "Return a list of Wise transfers" do
            summary "List an organization's Wise transfers"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::WiseTransfer
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Wise Transfers"]
            nickname "list-an-organizations-wise-transfers"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :wise_transfers?, namespace: Authz::Api)
            present wise_transfers, with: Api::Entities::WiseTransfer, **type_expansion(expand: %w[wise_transfer])
          end
        end

        resource :check_deposits do
          desc "Return a list of check deposits" do
            summary "List an organization's check deposits"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::CheckDeposit
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Check Deposits"]
            nickname "list-an-organizations-check-deposits"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :check_deposits?, namespace: Authz::Api)
            present check_deposits, with: Api::Entities::CheckDeposit, **type_expansion(expand: %w[check_deposit])
          end
        end

        resource :reimbursed_expenses do
          desc "Return a list of reimbursed expenses" do
            summary "List an organization's reimbursed expenses"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::ReimbursedExpense
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Reimbursed Expenses"]
            nickname "list-an-organizations-reimbursed-expenses"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :reimbursed_expenses?, namespace: Authz::Api)
            present reimbursed_expenses, with: Api::Entities::ReimbursedExpense, **type_expansion(expand: %w[reimbursed_expense])
          end
        end

        resource :hcb_fees do
          desc "Return a list of HCB fees" do
            summary "List an organization's HCB fees"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::HcbFee
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["HCB Fees"]
            nickname "list-an-organizations-hcb-fees"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :hcb_fees?, namespace: Authz::Api)
            present hcb_fees, with: Api::Entities::HcbFee, **type_expansion(expand: %w[hcb_fee])
          end
        end

        resource :invoices do
          desc "Return a list of invoices" do
            summary "List an organization's invoices"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Invoice
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Invoices"]
            nickname "list-an-organizations-invoices"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :invoices?, namespace: Authz::Api)
            present invoices, with: Api::Entities::Invoice, **type_expansion(expand: %w[invoice])
          end
        end

        resource :ach_transfers do
          desc "Return a list of ACH transfers" do
            summary "List an organization's ACH transfers"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::AchTransfer
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["ACH Transfers"]
            nickname "list-an-organizations-ach-transfers"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :ach_transfers?, namespace: Authz::Api)
            present ach_transfers, with: Api::Entities::AchTransfer, **type_expansion(expand: %w[ach_transfer])
          end
        end

        resource :checks do
          desc "Return a list of checks" do
            summary "List an organization's checks"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Check
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Checks"]
            nickname "list-an-organizations-checks"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :checks?, namespace: Authz::Api)
            present checks, with: Api::Entities::Check, **type_expansion(expand: %w[check])
          end
        end

        resource :cards do
          desc "Return a list of cards" do
            summary "List an organization's cards"
            detail ""
            produces ["application/json"]
            consumes ["application/json"]
            is_array true
            success Entities::Card
            failure [[404, "Organization not found. Check the id/slug and make sure Transparency Mode is on.", Entities::ApiError]]
            tags ["Cards"]
            nickname "list-an-organizations-cards"
          end
          params do
            use :pagination, per_page: 50, max_per_page: 100
            use :expand
          end
          get do
            Authz.for(nil).authorize!(org, to: :cards?, namespace: Authz::Api)
            present cards, with: Api::Entities::Card, **type_expansion(expand: %w[card])
          end
        end

      end

    end

    resource :card_charges do
      desc "Return a card charge" do
        summary "Get a card charge"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::CardCharge
        failure [[404, "Card charge not found. Check the ID.", Entities::ApiError]]
        tags ["Card Charges"]
        nickname "get-a-card-charge"
      end
      params do
        requires :card_charge_id, type: String, desc: "Card charge ID"
        use :expand
      end
      route_param :card_charge_id do
        get do
          Authz.for(nil).authorize!(card_charge, to: :show?, with: Authz::Api::CardChargePolicy)
          present card_charge, with: Api::Entities::CardCharge, **type_expansion(expand: %w[card_charge])
        end
      end
    end

    resource :donations do
      desc "Return a single donation" do
        summary "Get a single donation"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Donation
        failure [[404, "Donation not found. Check the ID.", Entities::ApiError]]
        tags ["Donations"]
        nickname "get-a-single-donation"
      end
      params do
        requires :donation_id, type: String, desc: "Donation ID"
        use :expand
      end
      route_param :donation_id do
        get do
          Authz.for(nil).authorize!(donation, to: :show?, namespace: Authz::Api)
          present donation, with: Api::Entities::Donation, **type_expansion(expand: %w[donation])
        end
      end
    end

    resource :transfers do
      desc "Return a single transfer" do
        summary "Get a single transfer"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Transfer
        failure [[404, "Transfer not found. Check the ID.", Entities::ApiError]]
        tags ["Transfers"]
        nickname "get-a-single-transfer"
      end
      params do
        requires :transfer_id, type: String, desc: "Transfer ID"
        use :expand
      end
      route_param :transfer_id do
        get do
          Authz.for(nil).authorize!(transfer, to: :show?, namespace: Authz::Api)
          present transfer, with: Api::Entities::Transfer, **type_expansion(expand: %w[transfer])
        end
      end
    end

    resource :wire_transfers do
      desc "Return a single wire transfer" do
        summary "Get a single wire transfer"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::WireTransfer
        failure [[404, "Wire transfer not found. Check the ID.", Entities::ApiError]]
        tags ["Wire Transfers"]
        nickname "get-a-single-wire-transfer"
      end
      params do
        requires :wire_transfer_id, type: String, desc: "Wire transfer ID"
        use :expand
      end
      route_param :wire_transfer_id do
        get do
          Authz.for(nil).authorize!(wire_transfer, to: :show?, with: Authz::Api::WirePolicy)
          present wire_transfer, with: Api::Entities::WireTransfer, **type_expansion(expand: %w[wire_transfer])
        end
      end
    end

    resource :wise_transfers do
      desc "Return a single Wise transfer" do
        summary "Get a single Wise transfer"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::WiseTransfer
        failure [[404, "Wise transfer not found. Check the ID.", Entities::ApiError]]
        tags ["Wise Transfers"]
        nickname "get-a-single-wise-transfer"
      end
      params do
        requires :wise_transfer_id, type: String, desc: "Wise transfer ID"
        use :expand
      end
      route_param :wise_transfer_id do
        get do
          Authz.for(nil).authorize!(wise_transfer, to: :show?, namespace: Authz::Api)
          present wise_transfer, with: Api::Entities::WiseTransfer, **type_expansion(expand: %w[wise_transfer])
        end
      end
    end

    resource :check_deposits do
      desc "Return a single check deposit" do
        summary "Get a single check deposit"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::CheckDeposit
        failure [[404, "Check deposit not found. Check the ID.", Entities::ApiError]]
        tags ["Check Deposits"]
        nickname "get-a-single-check-deposit"
      end
      params do
        requires :check_deposit_id, type: String, desc: "Check deposit ID"
        use :expand
      end
      route_param :check_deposit_id do
        get do
          Authz.for(nil).authorize!(check_deposit, to: :show?, namespace: Authz::Api)
          present check_deposit, with: Api::Entities::CheckDeposit, **type_expansion(expand: %w[check_deposit])
        end
      end
    end

    resource :reimbursed_expenses do
      desc "Return a single reimbursed expense" do
        summary "Get a single reimbursed expense"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::ReimbursedExpense
        failure [[404, "Reimbursed expense not found. Check the ID.", Entities::ApiError]]
        tags ["Reimbursed Expenses"]
        nickname "get-a-single-reimbursed-expense"
      end
      params do
        requires :reimbursed_expense_id, type: String, desc: "Reimbursed expense ID"
        use :expand
      end
      route_param :reimbursed_expense_id do
        get do
          Authz.for(nil).authorize!(reimbursed_expense, to: :show?, with: Authz::Api::ReimbursedExpensePolicy)
          present reimbursed_expense, with: Api::Entities::ReimbursedExpense, **type_expansion(expand: %w[reimbursed_expense])
        end
      end
    end

    resource :hcb_fees do
      desc "Return a single HCB fee" do
        summary "Get a single HCB fee"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::HcbFee
        failure [[404, "HCB fee not found. Check the ID.", Entities::ApiError]]
        tags ["HCB Fees"]
        nickname "get-a-single-hcb-fee"
      end
      params do
        requires :hcb_fee_id, type: String, desc: "HCB fee ID"
        use :expand
      end
      route_param :hcb_fee_id do
        get do
          Authz.for(nil).authorize!(hcb_fee, to: :show?, with: Authz::Api::HcbFeePolicy)
          present hcb_fee, with: Api::Entities::HcbFee, **type_expansion(expand: %w[hcb_fee])
        end
      end
    end

    resource :invoices do
      desc "Return a single invoice" do
        summary "Get a single invoice"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Invoice
        failure [[404, "Invoice not found. Check the ID.", Entities::ApiError]]
        tags ["Invoices"]
        nickname "get-a-single-invoice"
      end
      params do
        requires :invoice_id, type: String, desc: "Invoice ID"
        use :expand
      end
      route_param :invoice_id do
        get do
          Authz.for(nil).authorize!(invoice, to: :show?, namespace: Authz::Api)
          present invoice, with: Api::Entities::Invoice, **type_expansion(expand: %w[invoice])
        end
      end
    end

    resource :ach_transfers do
      desc "Return a single ACH transfer" do
        summary "Get a single ACH transfer"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::AchTransfer
        failure [[404, "ACH transfer not found. Check the ID.", Entities::ApiError]]
        tags ["ACH Transfers"]
        nickname "get-a-single-ach-transfer"
      end
      params do
        requires :ach_transfer_id, type: String, desc: "ACH transfer ID"
        use :expand
      end
      route_param :ach_transfer_id do
        get do
          Authz.for(nil).authorize!(ach_transfer, to: :show?, namespace: Authz::Api)
          present ach_transfer, with: Api::Entities::AchTransfer, **type_expansion(expand: %w[ach_transfer])
        end
      end
    end

    resource :checks do
      desc "Return a single check" do
        summary "Get a single check"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Check
        failure [[404, "Check not found. Check the ID.", Entities::ApiError]]
        tags ["Checks"]
        nickname "get-a-single-check"
      end
      params do
        requires :check_id, type: String, desc: "Check ID"
        use :expand
      end
      route_param :check_id do
        get do
          Authz.for(nil).authorize!(check, to: :show?, namespace: Authz::Api)
          present check, with: Api::Entities::Check, **type_expansion(expand: %w[check])
        end
      end
    end

    resource :cards do
      desc "Return a single card" do
        summary "Get a single card"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Card
        failure [[404, "Card not found. Check the ID.", Entities::ApiError]]
        tags ["Cards"]
        nickname "get-a-single-card"
      end
      params do
        requires :card_id, type: String, desc: "Card ID"
        use :expand
      end
      route_param :card_id do
        get do
          Authz.for(nil).authorize!(card, to: :show?, namespace: Authz::Api)
          present card, with: Api::Entities::Card, **type_expansion(expand: %w[card])
        end
      end
    end

    resource :transactions do
      desc "Return a single transaction" do
        summary "Get a single transaction"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Transaction
        failure [[404, "Transaction not found. Check the ID.", Entities::ApiError]]
        tags ["Transactions"]
        nickname "get-a-single-transaction"
      end
      params do
        requires :transaction_id, type: String, desc: "Transaction ID"
        use :expand
      end
      route_param :transaction_id do
        get do
          Authz.for(nil).authorize!(transaction, to: :show?, namespace: Authz::Api)
          options = type_expansion(expand: %w[transaction])
          present Models::LedgerTransaction.resolve(transaction, options), with: Api::Entities::Transaction, **options
        end
      end
    end

    resource :activities do
      desc "Return a single activity" do
        summary "Get a single activity"
        detail ""
        produces ["application/json"]
        consumes ["application/json"]
        success Entities::Activity
        failure [[404, "Activity not found. Check the ID.", Entities::ApiError]]
        tags ["Activities"]
        nickname "get-a-single-activity"
      end
      params do
        requires :activity_id, type: String, desc: "Activity ID"
        use :expand
      end
      route_param :activity_id do
        get do
          Authz.for(nil).authorize!(activity, to: :show?, with: Authz::Api::ActivityPolicy)
          present activity, with: Api::Entities::Activity, **type_expansion(expand: %w[organization transaction])
        end
      end
    end

    # Handle validation errors
    rescue_from Grape::Exceptions::ValidationErrors do |e|
      error!({ message: e.message }, 400)
    end

    # Handle 404 errors (catch all)
    route :any, "*path" do
      error!({ message: "Path not found. Please see the documentation (https://hcb.hackclub.com/docs/api/v3/) for all available paths." }, 404)
    end

    # Handle unexpected errors
    rescue_from ActiveRecord::RecordNotFound do
      error!({ message: "Not found." }, 404)
    end
    # Grape matches by class, not ===, so it can't use Authz::NotAuthorized.
    # Remove Pundit::NotAuthorizedError with Pundit.
    rescue_from Pundit::NotAuthorizedError, ActionPolicy::Unauthorized do
      error!({ message: "Not authorized." }, 403)
    end
    rescue_from :all do |e|
      Rails.error.report(e, handled: false, severity: :error, source: "api")

      # Provide error message in api response ONLY in development mode
      msg = if Rails.env.development?
              e.message
            else
              "A server error has occurred."
            end
      error!({ message: msg }, 500)
    end

    add_swagger_documentation(
      info: {
        title: "The HCB API",
        description: "The HCB API is an unauthenticated REST API that allows you to read public information
                      from organizations with <a href='https://blog.hcb.hackclub.com/posts/transparent-finances-optional-feature-151427'>Transparency Mode</a>
                      enabled.
                      <br><br><strong>Questions or suggestions?</strong>
                      <br>Reach us in the #hcb channel on the <a href='https://hackclub.com/slack'>Hack Club Slack</a>
                      or email <a href='mailto:hcb@hackclub.com'>hcb@hackclub.com</a>.
                      <br><br>Happy hacking! ✨",
        contact_name: "HCB",
        contact_email: "hcb@hackclub.com",
      },
      doc_version: "3.0.0",
      models: [
        Entities::Organization,
        Entities::Transaction,
        Entities::CardCharge,
        Entities::AchTransfer,
        Entities::Check,
        Entities::Transfer,
        Entities::WireTransfer,
        Entities::WiseTransfer,
        Entities::CheckDeposit,
        Entities::ReimbursedExpense,
        Entities::HcbFee,
        Entities::Donation,
        Entities::Invoice,
        Entities::Card,
        Entities::User,
        Entities::Activity,
        Entities::ApiError
      ],
      array_use_braces: true,
      tags: [
        {
          name: "Organizations",
        },
        {
          name: "Transactions",
        },
        {
          name: "Card Charges",
        },
        {
          name: "Donations",
        },
        {
          name: "Invoices",
        },
        {
          name: "Checks",
        },
        {
          name: "ACH Transfers",
        },
        {
          name: "Transfers"
        },
        {
          name: "Wire Transfers"
        },
        {
          name: "Wise Transfers"
        },
        {
          name: "Check Deposits"
        },
        {
          name: "Reimbursed Expenses"
        },
        {
          name: "HCB Fees"
        },
        {
          name: "Cards"
        },
        {
          name: "Activities"
        }
      ]
    )

  end
end
